begin;
create table if not exists public.guild_membership_approvals(
 user_id uuid primary key references auth.users(id) on delete cascade,
 approved_by uuid references auth.users(id) on delete set null,approved_at timestamptz not null default now()
);
alter table public.guild_membership_approvals enable row level security;
revoke all on public.guild_membership_approvals from public,anon,authenticated;
create or replace function public.guild_is_approved_v1(p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_user_id is not null and (exists(select 1 from public.quest_admins a where a.user_id=p_user_id) or exists(select 1 from public.guild_membership_approvals a where a.user_id=p_user_id));
$$;
create or replace function public.guild_require_approved_v1()
returns void language plpgsql stable security definer set search_path='' as $$
begin if not public.guild_is_approved_v1(auth.uid()) then raise exception '관리자 이용 승인이 필요합니다.' using errcode='42501';end if;end;
$$;
create or replace function public.admin_set_member_approval_v1(p_user_id uuid,p_approved boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.guild_require_admin_v1();
 if p_approved is null or not exists(select 1 from public.guild_profiles p where p.user_id=p_user_id) then raise exception '회원과 승인 상태를 확인해 주세요.' using errcode='22023';end if;
 if exists(select 1 from public.quest_admins a where a.user_id=p_user_id) and not p_approved then raise exception '관리자 계정은 이용 승인을 해제할 수 없습니다.' using errcode='22023';end if;
 if p_approved then insert into public.guild_membership_approvals(user_id,approved_by) values(p_user_id,auth.uid()) on conflict(user_id) do update set approved_by=excluded.approved_by,approved_at=now();
 else
  if exists(select 1 from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=p_user_id and b.state='active') then raise exception '진행 중인 토벌에서 제거한 뒤 승인을 해제해 주세요.';end if;
  delete from public.guild_membership_approvals where user_id=p_user_id;end if;
 return jsonb_build_object('status','saved','approved',p_approved);
end;
$$;
create or replace function public.admin_get_member_approvals_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return(select coalesce(jsonb_agg(jsonb_build_object('user_id',p.user_id,'approved',public.guild_is_approved_v1(p.user_id),'is_admin',exists(select 1 from public.quest_admins a where a.user_id=p.user_id))),'[]'::jsonb) from public.guild_profiles p);end;
$$;
create or replace function public.get_my_access_v1()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 return jsonb_build_object('approved',public.guild_is_approved_v1(auth.uid()),'is_admin',exists(select 1 from public.quest_admins a where a.user_id=auth.uid()),'server_time',now());
end;
$$;
-- Keep the actual purchase RPC on the same resale-aware wallet ledger.
create or replace function public.purchase_shop_item(p_item_id text,p_quantity integer)
returns text language plpgsql security definer set search_path='' as $$
begin perform public.guild_require_approved_v1();return public.buy_shop_item(p_item_id,p_quantity);end;
$$;
create or replace function public.raid_guard_join_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare closed boolean;
begin
 if not public.guild_is_approved_v1(new.user_id) then raise exception '이용 승인이 필요한 캐릭터입니다.' using errcode='42501';end if;
 if exists(select 1 from public.quest_limits q where q.quest_id=new.quest_id and q.category='raid') and exists(select 1 from public.guild_profiles p where p.user_id=new.user_id and p.hp<=0) then raise exception 'HP가 0인 캐릭터는 토벌에 참여할 수 없습니다.' using errcode='22023';end if;
 perform 1 from public.quest_limits q where q.quest_id=new.quest_id for update;
 if current_setting('guild.admin_roster',true)=new.quest_id and exists(select 1 from public.quest_admins a where a.user_id=auth.uid()) then return new;end if;
 select recruitment_closed into closed from public.quest_limits where quest_id=new.quest_id;
 if closed then raise exception '모집이 마감되었습니다.' using errcode='22023';end if;
 if exists(select 1 from public.raid_battles b where b.quest_id=new.quest_id and b.state<>'waiting') then raise exception '이미 시작된 토벌입니다.' using errcode='22023';end if;
 return new;
end;
$$;
-- The original RPC implementations remain private. Public entry points check approval,
-- including legacy clients and direct calls, while preserving argument names/defaults.
do $$
declare f record;raw_name text;raw_oid oid;arg_types text;args text;body text;result text;
begin
 for f in select p.*,pg_get_function_identity_arguments(p.oid) as identity_args,pg_get_function_arguments(p.oid) as declaration_args,pg_get_function_result(p.oid) as result_type
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname=any(array[
 'get_quest_status','get_visible_quests_v1','get_quest_details_v3','get_item_targets_v3','join_quest',
 'get_shop_items','get_my_purchases','get_my_inventory','get_my_used_items','get_my_used_items_v3','get_my_profile_summary_v1','get_my_completed_quests_v1',
 'buy_shop_item','use_shop_item','use_shop_item_v3','use_shop_item_v2','use_shop_items_bulk_v1','sell_my_item_v1',
 'get_raid_page_v1','raid_get_state_v1','raid_get_logs_v1','raid_start_v1','raid_submit_action_v1','raid_submit_choice_v2','raid_attack_v1','raid_get_inventory_v2'])
 loop
  raw_name:='guild_raw_'||f.proname;arg_types:=oidvectortypes(f.proargtypes);
  select p.oid into raw_oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname=raw_name and p.proargtypes=f.proargtypes;
  if raw_oid is null then execute format('alter function public.%I(%s) rename to %I',f.proname,f.identity_args,raw_name);end if;
  execute format('revoke all on function public.%I(%s) from public,anon,authenticated',raw_name,arg_types);
  select coalesce(string_agg('$'||g::text,','),'') into args from generate_series(1,f.pronargs) g;
  if f.proretset then result:='return query select * from public.'||quote_ident(raw_name)||'('||args||');';
  elsif f.prorettype='void'::regtype then result:='perform public.'||quote_ident(raw_name)||'('||args||');return;';
  else result:='return public.'||quote_ident(raw_name)||'('||args||');';end if;
  body:='begin perform public.guild_require_approved_v1();';
  if f.proname='raid_start_v1' then body:=body||'if exists(select 1 from public.quest_participants e join public.guild_profiles p on p.user_id=e.user_id where e.quest_id=$1 and (p.hp<=0 or not public.guild_is_approved_v1(e.user_id))) then raise exception ''승인되지 않았거나 HP가 0인 참여자가 있습니다. 명단을 확인해 주세요.'' using errcode=''22023'';end if;';end if;
  if f.proname='raid_get_state_v1' then body:=body||'if exists(select 1 from public.guild_admin_item_ledger l join public.raid_battles b on b.quest_id=l.quest_id where l.kind=''use'' and l.quest_id=$1 and l.target_user_id=auth.uid() and l.created_at>=b.started_at) and not exists(select 1 from public.raid_members m where m.quest_id=$1 and m.user_id=auth.uid()) then return jsonb_build_object(''quest_id'',$1,''state'',''returned'',''finished'',true,''user_reward'',0);end if;';end if;
  if f.proname='raid_submit_choice_v2' then body:=body||'if $3=''item'' and exists(select 1 from public.guild_profiles p where p.user_id=$5 and p.hp<=0) then raise exception ''행동불능 대상은 회복 대기 종료 후에 회복할 수 있습니다.'' using errcode=''22023'';end if;';end if;
  body:=body||result||' end;';
  execute format('create or replace function public.%I(%s) returns %s language plpgsql security definer set search_path='''' as %L',f.proname,f.declaration_args,f.result_type,body);
  execute format('revoke all on function public.%I(%s) from public,anon',f.proname,arg_types);
  execute format('grant execute on function public.%I(%s) to authenticated',f.proname,arg_types);
 end loop;
end;
$$;
-- Preserve helper OIDs used by existing RLS / realtime policies.
do $$
declare f record;source text;
begin
 for f in select p.*,pg_get_function_arguments(p.oid) as args from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and p.proname in ('raid_can_access_v1','raid_can_observe_v2') loop
  if position('guild_is_approved_v1' in f.prosrc)=0 then
   source:='select public.guild_is_approved_v1(auth.uid()) and coalesce(('||regexp_replace(f.prosrc,';[[:space:]]*$','','g')||'),false);';
   execute format('create or replace function public.%I(%s) returns boolean language sql stable security definer set search_path='''' as %L',f.proname,f.args,source);
  end if;
 end loop;
end;
$$;
-- Administrative supplies are separate from normal shops and the 25-slot inventory.
create table if not exists public.guild_admin_item_ledger(
 request_id uuid primary key,owner_id uuid not null references auth.users(id) on delete cascade,
 item_key text not null default 'forced-return-scroll' check(item_key='forced-return-scroll'),
 kind text not null check(kind in ('seed','grant','use')),quantity_delta integer not null check(quantity_delta<>0),
 actor_id uuid not null,quest_id text,target_user_id uuid,created_at timestamptz not null default now()
);
create unique index if not exists guild_admin_item_seed_unique on public.guild_admin_item_ledger(owner_id,item_key) where kind='seed';
alter table public.guild_admin_item_ledger enable row level security;revoke all on public.guild_admin_item_ledger from public,anon,authenticated;
create or replace function public.guild_seed_admin_inventory_v1()
returns trigger language plpgsql security definer set search_path='' as $$
begin insert into public.guild_admin_item_ledger(request_id,owner_id,kind,quantity_delta,actor_id) values(gen_random_uuid(),new.user_id,'seed',1,new.user_id) on conflict do nothing;return new;end;
$$;
drop trigger if exists guild_seed_admin_inventory on public.quest_admins;
create trigger guild_seed_admin_inventory after insert on public.quest_admins for each row execute function public.guild_seed_admin_inventory_v1();
insert into public.guild_admin_item_ledger(request_id,owner_id,kind,quantity_delta,actor_id) select gen_random_uuid(),a.user_id,'seed',1,a.user_id from public.quest_admins a on conflict do nothing;
create or replace function public.admin_get_private_inventory_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return jsonb_build_object('item_id','forced-return-scroll','item_name','강제 송환 주문서','quantity',coalesce((select sum(quantity_delta) from public.guild_admin_item_ledger where owner_id=auth.uid()),0));end;
$$;
create or replace function public.admin_add_return_scrolls_v1(p_request_id uuid,p_quantity integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prev public.guild_admin_item_ledger%rowtype;
begin
 perform public.guild_require_admin_v1();if p_request_id is null or p_quantity is null or p_quantity not between 1 and 1000 then raise exception '수량은 1~1000개입니다.' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('admin-item:'||auth.uid()::text,0));
 select * into prev from public.guild_admin_item_ledger where request_id=p_request_id;
 if found then if prev.owner_id<>auth.uid() or prev.kind<>'grant' or prev.quantity_delta<>p_quantity then raise exception '다른 요청에 사용된 번호입니다.';end if;
 else insert into public.guild_admin_item_ledger(request_id,owner_id,kind,quantity_delta,actor_id) values(p_request_id,auth.uid(),'grant',p_quantity,auth.uid());end if;
 return public.admin_get_private_inventory_v1();
end;
$$;
create or replace function public.admin_force_return_v1(p_request_id uuid,p_quest_id text,p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prev public.guild_admin_item_ledger%rowtype;state text;
begin
 perform public.guild_require_admin_v1();if p_request_id is null or p_quest_id is null or p_user_id is null then raise exception '요청 번호와 토벌·참여자를 확인해 주세요.';end if;
 perform 1 from public.quest_limits where quest_id=p_quest_id for update;
 select b.state into state from public.raid_battles b where b.quest_id=p_quest_id for update;
 perform pg_advisory_xact_lock(hashtextextended('admin-item:'||auth.uid()::text,0));
 select * into prev from public.guild_admin_item_ledger where request_id=p_request_id;
 if found then
  if prev.owner_id<>auth.uid() or prev.kind<>'use' or prev.quest_id<>p_quest_id or prev.target_user_id<>p_user_id then raise exception '다른 요청에 사용된 번호입니다.';end if;
  return jsonb_build_object('status','returned');
 end if;
 if state is distinct from 'active' then raise exception '진행 중인 토벌만 송환할 수 있습니다.' using errcode='22023';end if;
 if coalesce((select sum(quantity_delta) from public.guild_admin_item_ledger where owner_id=auth.uid()),0)<1 then raise exception '강제 송환 주문서가 없습니다.' using errcode='22023';end if;
 if not exists(select 1 from public.raid_members m where m.quest_id=p_quest_id and m.user_id=p_user_id) then raise exception '현재 토벌 참여자를 선택해 주세요.';end if;
 perform public.admin_change_raid_member_v1(p_quest_id,p_user_id,'remove');
 insert into public.guild_admin_item_ledger(request_id,owner_id,kind,quantity_delta,actor_id,quest_id,target_user_id) values(p_request_id,auth.uid(),'use',-1,auth.uid(),p_quest_id,p_user_id);
 return jsonb_build_object('status','returned');
end;
$$;
revoke all on function public.guild_is_approved_v1(uuid),public.guild_require_approved_v1(),public.guild_seed_admin_inventory_v1() from public,anon,authenticated;
revoke all on function public.get_my_access_v1() from public,anon;
grant execute on function public.get_my_access_v1() to authenticated;
revoke all on function public.admin_set_member_approval_v1(uuid,boolean),public.admin_get_member_approvals_v1(),public.admin_get_private_inventory_v1(),public.admin_add_return_scrolls_v1(uuid,integer),public.admin_force_return_v1(uuid,text,uuid),public.purchase_shop_item(text,integer) from public,anon;
grant execute on function public.admin_set_member_approval_v1(uuid,boolean),public.admin_get_member_approvals_v1(),public.admin_get_private_inventory_v1(),public.admin_add_return_scrolls_v1(uuid,integer),public.admin_force_return_v1(uuid,text,uuid),public.purchase_shop_item(text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
