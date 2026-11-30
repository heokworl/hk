-- 관리자 행동불능 해제. 기존 회복 정책 설치 후 전체 실행.
begin;
create table if not exists public.guild_admin_revivals(request_id uuid primary key,admin_id uuid references auth.users(id) on delete set null,user_ids uuid[] not null,result jsonb not null,created_at timestamptz not null default now());
alter table public.guild_admin_revivals enable row level security;
revoke all on public.guild_admin_revivals from public,anon,authenticated;
create or replace function public.guild_guard_recovery_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare active_quest text;source text:=current_setting('guild.recovery_source',true);valid_turn boolean:=false;
begin
 if tg_op='UPDATE' and source='admin_revive' then
  perform public.guild_require_admin_v1();
  if old.hp<>0 or new.hp<>60 or new.mp<>old.mp or new.recovery_until is not null or new.downed_at is not null then raise exception '관리자 행동불능 해제 요청이 올바르지 않습니다.' using errcode='22023';end if;
  return new;
 end if;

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
create or replace function public.admin_revive_members_v1(p_request_id uuid,p_user_ids uuid[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare ids uuid[];prior public.guild_admin_revivals%rowtype;lock_user uuid;q text;n integer;result jsonb;previous_source text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or p_user_ids is null or cardinality(p_user_ids) not between 1 and 1000 then raise exception '해제할 이용자를 선택해 주세요.' using errcode='22023';end if;
 select array_agg(distinct u order by u) into ids from unnest(p_user_ids) u where u is not null;
 if ids is null then raise exception '해제할 이용자를 선택해 주세요.' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text,0));
 select * into prior from public.guild_admin_revivals where request_id=p_request_id;
 if found then
 if prior.admin_id is distinct from auth.uid() or prior.user_ids<>ids then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;
 return prior.result;end if;
 perform b.quest_id from public.raid_battles b where b.state='active' and exists(select 1 from public.raid_members m where m.quest_id=b.quest_id and m.user_id=any(ids)) order by b.quest_id for update;
 for lock_user in select unnest(ids) order by 1 loop
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||lock_user::text,0));end loop;
 perform p.user_id from public.guild_profiles p where p.user_id=any(ids) order by p.user_id for update;
 if exists(select 1 from unnest(ids) u where not exists(select 1 from public.guild_profiles p where p.user_id=u)) then raise exception '존재하지 않는 이용자가 포함되어 있습니다.' using errcode='22023';end if;
 previous_source:=pg_catalog.current_setting('guild.recovery_source',true);
 perform pg_catalog.set_config('guild.recovery_source','admin_revive',true);
 update public.guild_profiles set hp=60,downed_at=null,recovery_until=null where user_id=any(ids) and hp=0;
 get diagnostics n=row_count;
 perform pg_catalog.set_config('guild.recovery_source',coalesce(previous_source,''),true);
 for q in select b.quest_id from public.raid_battles b where b.state='active' and exists(select 1 from public.raid_members m where m.quest_id=b.quest_id and m.user_id=any(ids)) order by b.quest_id loop
 if n>0 then
 insert into public.raid_logs(quest_id,turn_no,kind,message) select quest_id,turn_no,'admin','관리자가 행동불능 해제를 적용했습니다.' from public.raid_battles where quest_id=q;
 update public.raid_battles set revision=revision+1,updated_at=now() where quest_id=q;
 end if;end loop;
 select jsonb_build_object('count',n,'members',coalesce(jsonb_agg(jsonb_build_object('user_id',user_id,'hp',hp,'mp',mp,'recovery_until',recovery_until)),'[]'::jsonb)) into result from public.guild_profiles where user_id=any(ids);
 insert into public.guild_admin_revivals(request_id,admin_id,user_ids,result) values(p_request_id,auth.uid(),ids,result);
 return result;
end;$$;
revoke all on function public.admin_revive_members_v1(uuid,uuid[]) from public,anon,authenticated;
grant execute on function public.admin_revive_members_v1(uuid,uuid[]) to authenticated;
notify pgrst,'reload schema';
commit;
