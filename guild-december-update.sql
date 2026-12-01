-- 천호 2026-12-01: MP 일일 회복 / 칭호 색상 / 개인 송환 주문서
begin;
do $requirements$ begin
 if to_regprocedure('public.guild_require_approved_v1()') is null or to_regprocedure('public.raid_resolve_turn_v1(text)') is null or to_regprocedure('public.raid_item_quantity_v2(uuid,text)') is null then raise exception '기존 회원 승인·토벌 DB 설정을 먼저 적용해 주세요.';end if;
end; $requirements$;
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
  update public.guild_profiles set hp=case when p.hp>0 and not active then least(200,hp+60) else hp end,mp=case when p.hp>0 and not active then least(200,mp+60) else mp end,last_daily_cycle=cycle where user_id=p_user_id;
 end if;
 perform set_config('guild.recovery_source',coalesce(prior,''),true);
end;
$$;

-- Retain the same 04:00 Asia/Seoul cycle and existing cron tick.
revoke all on function public.guild_recover_member_v1(uuid,boolean) from public,anon,authenticated;
alter table public.guild_titles add column if not exists color text;
update public.guild_titles set color=case
 when emblem in ('flame','sword','spark','dragon') then '#FF819C'
 when emblem in ('gate','moon','eye','hourglass') then '#B8A4FF'
 when emblem in ('snow','wing','compass') then '#8BCBFF'
 when emblem in ('heart','lotus','paw') then '#83DDB5'
 when emblem in ('crown','star','laurel','sun','bolt','ribbon') then '#F3CB73'
 else '#CCD8EB' end where color is null;
alter table public.guild_titles alter column color set default '#CCD8EB';
alter table public.guild_titles alter column color set not null;
do $color_constraint$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.guild_titles'::regclass and conname='guild_title_color_hex') then
 alter table public.guild_titles add constraint guild_title_color_hex check(color ~ '^#[0-9A-Fa-f]{6}$');end if;
end; $color_constraint$;
-- Extend JSON without replacing unrelated customisations in existing read functions.
do $title_reads$
declare f record;s text;
begin
 for f in select p.oid,p.proname,pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in ('get_my_character_v1','admin_get_hunter_workspace_v1','admin_get_titles_v1') and p.pronargs=0 loop
 s:=f.def;
 if position('t.color' in s)=0 and position('''color'',color' in s)=0 then
 s:=replace(s,'''emblem'',t.emblem','''color'',t.color,''emblem'',t.emblem');
 s:=replace(s,'''emblem'',emblem','''color'',color,''emblem'',emblem');
 if s=f.def then raise exception '칭호 조회 함수 %를 확인해 주세요.',f.proname;end if;
 execute s;end if;end loop;
end; $title_reads$;
create or replace function public.admin_create_title_v2(p_request_id uuid,p_label text,p_emblem text,p_description text,p_color text)
returns jsonb language plpgsql security definer set search_path='' as $create_title$
declare prior public.guild_identity_requests%rowtype;payload jsonb;result jsonb;label_text text:=regexp_replace(btrim(p_label),'[[:space:]]+',' ','g');description_text text:=btrim(coalesce(p_description,''));new_id text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or label_text is null or char_length(label_text) not between 1 and 32 or p_label ~ '[[:cntrl:]]' or char_length(description_text)>240 or p_color is null or p_color !~ '^#[0-9A-Fa-f]{6}$' or not exists(select 1 from public.guild_title_icons where id=p_emblem) then raise exception '칭호 이름·아이콘·색상을 확인해 주세요.' using errcode='22023';end if;
 payload:=jsonb_build_object('label',label_text,'emblem',p_emblem,'description',description_text,'color',upper(p_color));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('identity-request:'||p_request_id::text,0));
 select * into prior from public.guild_identity_requests where request_id=p_request_id;
 if found then if prior.actor_id is distinct from auth.uid() or prior.operation<>'create-color' or prior.payload<>payload then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return prior.result;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('title-name:'||lower(label_text),0));
 if exists(select 1 from public.guild_titles where lower(regexp_replace(btrim(label),'[[:space:]]+',' ','g'))=lower(label_text)) then raise exception '이미 같은 이름의 칭호가 있습니다.' using errcode='23505';end if;
 new_id:='title-'||gen_random_uuid()::text;
 insert into public.guild_titles(id,label,emblem,description,requires_grant,color) values(new_id,label_text,p_emblem,description_text,true,upper(p_color));
 result:=jsonb_build_object('title_id',new_id,'label',label_text,'emblem',p_emblem,'color',upper(p_color));
 insert into public.guild_identity_requests(request_id,actor_id,operation,payload,result) values(p_request_id,auth.uid(),'create-color',payload,result);
 return result;
end; $create_title$;

-- Normal inventory units use the same grant / consumption / restoration ledger.
insert into public.shop_items(id,name,description,price_g,active,is_event,hp_restore,mp_restore)
values('forced-return-scroll','강제 송환 주문서','대상 1명을 현재 HP·MP 그대로 진행 중인 토벌에서 귀환시킵니다. 미처리 행동은 취소되고 토벌 참여가 종료됩니다.',1,false,true,0,0)
on conflict(id) do update set is_event=true,active=false,hp_restore=0,mp_restore=0;
create table if not exists public.guild_personal_returns(
 request_id uuid primary key,actor_id uuid not null references auth.users(id),target_id uuid not null references auth.users(id),quest_id text not null,created_at timestamptz not null default now());
alter table public.guild_personal_returns enable row level security;
revoke all on public.guild_personal_returns from public,anon,authenticated;
create or replace function public.use_return_scroll_v1(p_request_id uuid,p_target_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $return_scroll$
declare uid uuid:=auth.uid();q text;b public.raid_battles%rowtype;prior public.guild_personal_returns%rowtype;u record;history jsonb;person text;
begin
 perform public.guild_require_approved_v1();
 if p_request_id is null or p_target_user_id is null then raise exception '대상을 선택해 주세요.' using errcode='22023';end if;
 if not exists(select 1 from public.quest_admins where user_id=uid) and exists(select 1 from public.quest_admins where user_id=p_target_user_id) then raise exception '관리자 계정은 대상으로 선택할 수 없습니다.' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('return-request:'||p_request_id::text,0));
 select * into prior from public.guild_personal_returns where request_id=p_request_id;
 if found then if prior.actor_id<>uid or prior.target_id<>p_target_user_id then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return jsonb_build_object('status','used','used_quantity',1,'returned',true,'quest_id',prior.quest_id);end if;
 select m.quest_id into q from public.raid_members m join public.raid_battles r on r.quest_id=m.quest_id where m.user_id=p_target_user_id and r.state='active' order by m.quest_id limit 1;
 if q is null then raise exception '진행 중인 토벌에 참여한 대상을 선택해 주세요.' using errcode='22023';end if;
 perform 1 from public.quest_limits where quest_id=q for update;
 select * into b from public.raid_battles where quest_id=q for update;
 if b.state<>'active' or not exists(select 1 from public.raid_members where quest_id=q and user_id=p_target_user_id) then raise exception '이미 종료되었거나 송환된 대상입니다.' using errcode='22023';end if;
 for u in select x.user_id from (select m.user_id from public.raid_members m where m.quest_id=q union select uid) x order by x.user_id loop
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||u.user_id::text,0));end loop;
 if public.raid_item_quantity_v2(uid,'forced-return-scroll')<1 then raise exception '사용 가능한 강제 송환 주문서가 없습니다.' using errcode='22023';end if;
 select username into person from public.guild_profiles where user_id=p_target_user_id;
 select coalesce(jsonb_agg(to_jsonb(a)),'[]'::jsonb) into history from public.raid_actions a where a.quest_id=q and (a.user_id=p_target_user_id or (a.target_user_id=p_target_user_id and a.resolved_at is null));
 delete from public.raid_actions where quest_id=q and resolved_at is null and (user_id=p_target_user_id or target_user_id=p_target_user_id);
 delete from public.raid_members where quest_id=q and user_id=p_target_user_id;
 delete from public.quest_participants where quest_id=q and user_id=p_target_user_id;
 insert into public.raid_roster_audit(quest_id,user_id,admin_id,operation,action_history) values(q,p_target_user_id,uid,'personal-return',history);
 insert into public.guild_personal_returns(request_id,actor_id,target_id,quest_id) values(p_request_id,uid,p_target_user_id,q);
 insert into public.shop_item_uses(user_id,item_id,target_user_id,hp_restored,mp_restored) values(uid,'forced-return-scroll',p_target_user_id,0,0);
 insert into public.raid_logs(quest_id,turn_no,kind,message) values(q,b.turn_no,'roster',person||' · 강제 송환 주문서로 귀환 · HP·MP 유지');
 update public.raid_battles set revision=revision+1,updated_at=now() where quest_id=q;
 perform public.raid_resolve_turn_v1(q);
 return jsonb_build_object('status','used','used_quantity',1,'returned',true,'target_name',person,'quest_id',q);
end; $return_scroll$;
-- Existing battle-consumption trigger must allow this audited instant-return operation.
do $existing_item_guard$
declare f text;patched text;
begin
 if to_regprocedure('public.raid_guard_item_use_v2()') is not null then
  f:=pg_get_functiondef('public.raid_guard_item_use_v2()'::regprocedure);
  if position('guild_personal_returns' in f)=0 then
   patched:=replace(f,'if new.raid_quest_id is null then',
    'if new.item_id=''forced-return-scroll'' and exists(select 1 from public.guild_personal_returns r where r.actor_id=new.user_id and r.target_id=new.target_user_id and r.created_at=now()) then return new;end if; if new.raid_quest_id is null then');
   if patched=f then raise exception '기존 아이템 사용 트리거가 예상 구조와 다릅니다. 변경 없이 중단했습니다.';end if;
   execute patched;
  end if;
 end if;
end; $existing_item_guard$;
-- Reject legacy consumption paths: they must never spend a scroll without returning someone.
create or replace function public.guild_guard_scroll_consumption_v1() returns trigger language plpgsql security definer set search_path='' as $scroll_guard$
begin
 if new.item_id='forced-return-scroll' and not exists(select 1 from public.guild_personal_returns r where r.actor_id=new.user_id and r.target_id=new.target_user_id and r.created_at=now()) then
 raise exception '강제 송환 주문서는 전용 송환 사용 기능으로 사용해 주세요.' using errcode='22023';end if;return new;
end; $scroll_guard$;
-- The request row is inserted before consumption so the guard validates the same transaction.
create or replace function public.guild_guard_scroll_reservation_v1() returns trigger language plpgsql security definer set search_path='' as $scroll_reservation$
begin if new.action_type='item' and new.item_id='forced-return-scroll' then raise exception '송환 주문서는 즉시 강제 송환 기능으로 사용해 주세요.' using errcode='22023';end if;return new;end; $scroll_reservation$;
drop trigger if exists guild_guard_scroll_reservation on public.raid_actions;
create trigger guild_guard_scroll_reservation before insert or update on public.raid_actions for each row execute function public.guild_guard_scroll_reservation_v1();
revoke all on function public.guild_guard_scroll_reservation_v1() from public,anon,authenticated;
drop trigger if exists guild_guard_scroll_consumption on public.shop_item_uses;
create trigger guild_guard_scroll_consumption before insert on public.shop_item_uses for each row execute function public.guild_guard_scroll_consumption_v1();
create or replace function public.guild_raid_state_v2(p_quest_id text) returns jsonb language plpgsql security definer set search_path='' as $raid_state$
begin
 perform public.guild_require_approved_v1();
 if exists(select 1 from public.guild_personal_returns r join public.raid_battles b on b.quest_id=r.quest_id where r.quest_id=p_quest_id and r.target_id=auth.uid() and r.created_at>=b.started_at) and not exists(select 1 from public.raid_members where quest_id=p_quest_id and user_id=auth.uid()) then return jsonb_build_object('quest_id',p_quest_id,'state','returned','finished',true,'user_reward',0);end if;
 return public.raid_get_state_v1(p_quest_id);
end; $raid_state$;
revoke all on function public.guild_guard_scroll_consumption_v1() from public,anon,authenticated;
revoke all on function public.admin_create_title_v2(uuid,text,text,text,text),public.use_return_scroll_v1(uuid,uuid),public.guild_raid_state_v2(text) from public,anon,authenticated;
grant execute on function public.admin_create_title_v2(uuid,text,text,text,text),public.use_return_scroll_v1(uuid,uuid),public.guild_raid_state_v2(text) to authenticated;
notify pgrst,'reload schema';
commit;
