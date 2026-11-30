begin;
-- Confirmed: a fixed 24-hour recovery window from reaching HP 0.
alter table public.guild_profiles add column if not exists downed_at timestamptz,
 add column if not exists recovery_until timestamptz,
 add column if not exists last_daily_cycle date not null default ((now() at time zone 'Asia/Seoul'-interval '4 hours')::date);
create or replace function public.guild_recovery_deadline_v1(p_at timestamptz)
returns timestamptz language sql stable security definer set search_path='' as $$
 select p_at+interval '24 hours';
$$;
create or replace function public.guild_guard_recovery_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare active_quest text;source text:=current_setting('guild.recovery_source',true);valid_turn boolean:=false;
begin
 if tg_op='INSERT' then
  if new.hp=0 then new.downed_at:=coalesce(new.downed_at,now());new.recovery_until:=coalesce(new.recovery_until,public.guild_recovery_deadline_v1(new.downed_at));end if;return new;
 end if;
 if old.hp>0 and new.hp=0 then new.downed_at:=now();new.recovery_until:=public.guild_recovery_deadline_v1(now());end if;
 if new.hp>old.hp or new.mp>old.mp then
  select b.quest_id into active_quest from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=old.user_id and b.state='active' limit 1;
  if old.hp=0 then
   if source is distinct from 'cooldown' or old.recovery_until is null or old.recovery_until>now() or active_quest is not null or new.hp<>60 or new.mp<>old.mp or new.recovery_until is not null then
    raise exception '행동불능 회복 대기 중에는 HP·MP를 회복할 수 없습니다.' using errcode='22023';end if;
  elsif active_quest is not null then
   valid_turn:=current_setting('guild.turn_heal',true)=active_quest and exists(select 1 from public.raid_actions a join public.raid_battles b on b.quest_id=a.quest_id where a.quest_id=active_quest and a.turn_no=b.turn_no and a.action_type='item' and a.target_user_id=old.user_id and a.resolved_at is null);
   if not coalesce(valid_turn,false) then raise exception '토벌 중 회복은 턴 아이템 행동으로만 가능합니다.' using errcode='22023';end if;
  end if;
 end if;
 return new;
end;
$$;
drop trigger if exists guild_guard_recovery on public.guild_profiles;
create trigger guild_guard_recovery before insert or update on public.guild_profiles for each row execute function public.guild_guard_recovery_v1();
update public.guild_profiles set downed_at=coalesce(downed_at,now()),recovery_until=coalesce(recovery_until,public.guild_recovery_deadline_v1(coalesce(downed_at,now()))) where hp=0 and recovery_until is null;
create or replace function public.guild_recover_member_v1(p_user_id uuid,p_daily boolean default false)
returns void language plpgsql security definer set search_path='' as $$
declare p public.guild_profiles%rowtype;cycle date:=(now() at time zone 'Asia/Seoul'-interval '4 hours')::date;active boolean;prior text;
begin
 -- Recovery never touches inventory: profile-only locks avoid shop/target deadlocks.
 select * into p from public.guild_profiles where user_id=p_user_id for update;
 if not found then return;end if;
 select exists(select 1 from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=p_user_id and b.state='active') into active;
 prior:=current_setting('guild.recovery_source',true);
 if p.hp=0 and p.recovery_until<=now() and not active then
  perform set_config('guild.recovery_source','cooldown',true);
  update public.guild_profiles set hp=60,downed_at=null,recovery_until=null,last_daily_cycle=cycle where user_id=p_user_id;
 elsif p_daily and p.last_daily_cycle<cycle then
  -- Skipped daily heals are marked, never queued for the end of a battle/cooldown.
  update public.guild_profiles set hp=case when p.hp>0 and not active then least(200,hp+60) else hp end,last_daily_cycle=cycle where user_id=p_user_id;
 end if;
 perform set_config('guild.recovery_source',coalesce(prior,''),true);
end;
$$;
create or replace function public.guild_recovery_tick_v1()
returns void language plpgsql security definer set search_path='' as $$
declare u record;
begin
 for u in select user_id from public.guild_profiles where last_daily_cycle<(now() at time zone 'Asia/Seoul'-interval '4 hours')::date or (hp=0 and recovery_until<=now()) order by user_id loop
  perform public.guild_recover_member_v1(u.user_id,true);
 end loop;
end;
$$;
create or replace function public.get_my_access_v1()
returns jsonb language plpgsql security definer set search_path='' as $$
declare p public.guild_profiles%rowtype;
begin
 if auth.uid() is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 perform public.guild_recover_member_v1(auth.uid(),false);
 select * into p from public.guild_profiles where user_id=auth.uid();
 return jsonb_build_object('approved',public.guild_is_approved_v1(auth.uid()),'is_admin',exists(select 1 from public.quest_admins a where a.user_id=auth.uid()),'server_time',now(),
 'hp',p.hp,'mp',p.mp,'recovery_until',p.recovery_until,'in_battle',exists(select 1 from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=auth.uid() and b.state='active'));
end;
$$;
revoke all on function public.guild_recovery_deadline_v1(timestamptz),public.guild_guard_recovery_v1(),public.guild_recover_member_v1(uuid,boolean),public.guild_recovery_tick_v1() from public,anon,authenticated;
revoke all on function public.get_my_access_v1() from public,anon;
grant execute on function public.get_my_access_v1() to authenticated;
create or replace function public.raid_resolve_turn_v1(p_quest_id text)
returns void language plpgsql security definer set search_path='' as $$
declare
 b public.raid_battles%rowtype; actor record; target record; eligible integer; submitted integer;
 damage integer; dhp integer; dmp integer;prior_turn_flag text;
begin
 select * into b from public.raid_battles where quest_id=p_quest_id for update;
 if not found or b.state<>'active' then return; end if;
 -- Lock inventory before profiles, in a stable order shared with action submission.
 for actor in select m.user_id from public.raid_members m where m.quest_id=p_quest_id order by m.user_id loop
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||actor.user_id::text,0));
 end loop;
 perform p.user_id from public.guild_profiles p join public.raid_members m on m.user_id=p.user_id
  where m.quest_id=p_quest_id order by p.user_id for update of p;
 select count(*),count(a.user_id) into eligible,submitted
 from public.raid_members m join public.guild_profiles p on p.user_id=m.user_id
 left join public.raid_actions a on a.quest_id=m.quest_id and a.user_id=m.user_id and a.turn_no=b.turn_no
 where m.quest_id=p_quest_id and p.hp>0
 and not exists(select 1 from public.quest_entry_blocks x where x.user_id=m.user_id and x.quest_key in ('*',p_quest_id));
 if eligible=0 then
  update public.raid_actions set resolved_at=now() where quest_id=p_quest_id and resolved_at is null;
  update public.raid_battles set state='defeat',finished_at=now(),revision=revision+1,updated_at=now() where quest_id=p_quest_id;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'defeat','전투 가능한 참여자가 없어 공략에 실패했습니다.');return;
 end if;
 if submitted<eligible then return; end if;
 insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'resolve','전원 행동 완료 · 아이템 효과, 공격, 보스 반격 순서로 적용합니다.');
 for actor in
  select a.*,p.username,p.hp,i.name as item_name,i.hp_restore,i.mp_restore
  from public.raid_actions a join public.guild_profiles p on p.user_id=a.user_id
  join public.shop_items i on i.id=a.item_id
  where a.quest_id=p_quest_id and a.turn_no=b.turn_no and a.action_type='item' and a.resolved_at is null
  order by a.created_at,a.user_id
 loop
  if actor.hp<=0 or exists(select 1 from public.quest_entry_blocks x where x.user_id=actor.user_id and x.quest_key in ('*',p_quest_id)) then
   insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'item',actor.username||' · 전투 불능 또는 참여 제한으로 아이템 예약 해제');
   continue;
  end if;
  select p.* into target from public.guild_profiles p join public.raid_members m on m.user_id=p.user_id
   where p.user_id=actor.target_user_id and m.quest_id=p_quest_id
   and not exists(select 1 from public.quest_entry_blocks x where x.user_id=p.user_id and x.quest_key in ('*',p_quest_id));
  if not found or (not exists(select 1 from public.quest_admins x where x.user_id=actor.user_id)
   and exists(select 1 from public.quest_admins x where x.user_id=actor.target_user_id)) then
   insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'item',actor.username||' · 유효한 사용 대상이 없어 아이템을 소모하지 않았습니다.');continue;
  end if;
  dhp:=greatest(0,least(actor.hp_restore,200-target.hp));dmp:=greatest(0,least(actor.mp_restore,200-target.mp));
  if public.raid_item_quantity_v2(actor.user_id,actor.item_id)<1
   or ((actor.hp_restore>0 or actor.mp_restore>0) and dhp=0 and dmp=0) then
   insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'item',actor.username||' · 수량이 없거나 회복할 수치가 없어 아이템을 소모하지 않았습니다.');continue;
  end if;
  if target.hp=0 or target.recovery_until is not null then
   insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'item',actor.username||' · 행동불능 대상 회복 불가 · 예약 해제');continue;
  end if;
  prior_turn_flag:=current_setting('guild.turn_heal',true);
  perform set_config('guild.turn_heal',p_quest_id,true);
  update public.guild_profiles set hp=target.hp+dhp,mp=target.mp+dmp where user_id=target.user_id;
  perform set_config('guild.turn_heal',coalesce(prior_turn_flag,''),true);
  insert into public.shop_item_uses(user_id,item_id,target_user_id,hp_restored,mp_restored,raid_quest_id,raid_turn_no)
   values(actor.user_id,actor.item_id,target.user_id,dhp,dmp,p_quest_id,b.turn_no);
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'item',
   actor.username||' → '||target.username||' · '||actor.item_name||' 1개 사용 · HP +'||dhp::text||' / MP +'||dmp::text);
 end loop;
 update public.raid_actions set resolved_at=now() where quest_id=p_quest_id and turn_no=b.turn_no and action_type='item' and resolved_at is null;
 for actor in
  select p.user_id,p.username from public.raid_actions a join public.guild_profiles p on p.user_id=a.user_id
  where a.quest_id=p_quest_id and a.turn_no=b.turn_no and a.action_type='attack' and p.hp>0
  and not exists(select 1 from public.quest_entry_blocks x where x.user_id=p.user_id and x.quest_key in ('*',p_quest_id))
  order by a.created_at,a.user_id
 loop
  damage:=least(b.boss_hp,b.player_damage);b.boss_hp:=b.boss_hp-damage;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'attack',actor.username||'의 공격 · 보스 HP -'||damage::text);
 end loop;
 update public.raid_actions set resolved_at=now() where quest_id=p_quest_id and turn_no=b.turn_no and resolved_at is null;
 if b.boss_hp=0 then
  update public.raid_battles set boss_hp=0,state='victory',finished_at=now(),revision=revision+1,updated_at=now() where quest_id=p_quest_id;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'victory','보스를 처치했습니다. 토벌 성공! 보상이 자동 정산됩니다.');return;
 end if;
 for actor in select p.user_id,p.username,p.hp from public.raid_members m join public.guild_profiles p on p.user_id=m.user_id
  where m.quest_id=p_quest_id and p.hp>0
  and not exists(select 1 from public.quest_entry_blocks x where x.user_id=m.user_id and x.quest_key in ('*',p_quest_id)) order by p.user_id
 loop
  damage:=least(actor.hp,b.boss_damage);
  update public.guild_profiles set hp=greatest(0,hp-b.boss_damage) where user_id=actor.user_id;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'counter',actor.username||'에게 보스 반격 · HP -'||damage::text);
 end loop;
 if not exists(select 1 from public.raid_members m join public.guild_profiles p on p.user_id=m.user_id
  where m.quest_id=p_quest_id and p.hp>0 and not exists(select 1 from public.quest_entry_blocks x where x.user_id=m.user_id and x.quest_key in ('*',p_quest_id))) then
  update public.raid_battles set boss_hp=b.boss_hp,state='defeat',finished_at=now(),revision=revision+1,updated_at=now() where quest_id=p_quest_id;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'defeat','참여자 전원이 전투 불능이 되어 공략에 실패했습니다.');
 else
  update public.raid_battles set boss_hp=b.boss_hp,turn_no=turn_no+1,revision=revision+1,updated_at=now() where quest_id=p_quest_id;
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no+1,'turn',(b.turn_no+1)::text||'턴을 시작합니다.');
 end if;
end;
$$;
create or replace function public.admin_restore_vitals_v1(p_user_ids uuid[],p_hp integer,p_mp integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ids uuid[];n integer;
begin
 perform public.guild_require_admin_v1();
 if p_hp is null or p_mp is null or p_hp not between 0 and 200 or p_mp not between 0 and 200 or p_hp+p_mp=0 or cardinality(p_user_ids) not between 1 and 1000 or p_user_ids is null then raise exception '캐릭터와 회복량을 확인해 주세요.' using errcode='22023';end if;
 select array_agg(distinct u order by u) into ids from unnest(p_user_ids) u where u is not null;
 if ids is null or exists(select 1 from unnest(ids) u where not exists(select 1 from public.guild_profiles p where p.user_id=u)) then raise exception '존재하지 않는 캐릭터입니다.' using errcode='22023';end if;
 perform p.user_id from public.guild_profiles p where p.user_id=any(ids) order by p.user_id for update;
 if exists(select 1 from public.guild_profiles p where p.user_id=any(ids) and p.hp=0) then raise exception '행동불능 회복 대기 중인 회원은 회복할 수 없습니다.' using errcode='22023';end if;
 if exists(select 1 from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=any(ids) and b.state='active') then raise exception '토벌 참여 중인 회원은 턴 밖에서 회복할 수 없습니다.' using errcode='22023';end if;
 update public.guild_profiles set hp=least(200,hp+p_hp),mp=least(200,mp+p_mp) where user_id=any(ids);
 get diagnostics n=row_count;return jsonb_build_object('status','restored','count',n);
end;
$$;
notify pgrst,'reload schema';
commit;
