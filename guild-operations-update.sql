begin;
create table if not exists public.guild_item_sales(
 request_id uuid primary key,user_id uuid not null references auth.users(id) on delete cascade,
 item_id text not null references public.shop_items(id),quantity integer not null check(quantity between 1 and 1000),
 unit_gold integer not null check(unit_gold>0),total_gold bigint not null check(total_gold=unit_gold::bigint*quantity),sold_at timestamptz not null default now()
);
alter table public.guild_item_sales enable row level security;
revoke all on public.guild_item_sales from public,anon,authenticated;
create or replace function public.guild_require_admin_v1()
returns void language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select 1 from public.quest_admins a where a.user_id=auth.uid()) then raise exception '관리자 권한이 필요합니다.' using errcode='42501';end if;
end;
$$;
create or replace function public.guild_inventory_rows_v1(p_user_id uuid)
returns table(item_id text,item_name text,description text,acquired_at timestamptz,acquisition_type text,quantity integer)
language sql stable security definer set search_path='' as $$
 with acquired as(
 select p.item_id,p.quantity::bigint as quantity,p.purchased_at as at,'구매'::text as kind from public.shop_purchases p where p.user_id=p_user_id
 union all select g.item_id,1::bigint,g.granted_at,'관리자 지급' from public.shop_item_grants g where g.user_id=p_user_id
 ), totals as(select a.item_id,sum(a.quantity) as qty,max(a.at) as at,
 case when bool_or(a.kind='구매') and bool_or(a.kind='관리자 지급') then '구매·관리자 지급' when bool_or(a.kind='관리자 지급') then '관리자 지급' else '구매' end as kind from acquired a group by a.item_id),
 deducted as(select u.item_id,count(*)::bigint as qty from public.shop_item_uses u where u.user_id=p_user_id and u.restored_at is null group by u.item_id
 union all select s.item_id,sum(s.quantity)::bigint from public.guild_item_sales s where s.user_id=p_user_id group by s.item_id),
 removed as(select d.item_id,sum(d.qty) as qty from deducted d group by d.item_id)
 select i.id,i.name,i.description,t.at,t.kind,greatest(t.qty-coalesce(r.qty,0),0)::integer from totals t join public.shop_items i on i.id=t.item_id left join removed r on r.item_id=t.item_id
 where t.qty-coalesce(r.qty,0)>0 order by t.at desc,i.name;
$$;
create or replace function public.get_my_inventory()
returns table(item_id text,item_name text,description text,acquired_at timestamptz,acquisition_type text,quantity integer)
language sql stable security definer set search_path='' as $$select * from public.guild_inventory_rows_v1(auth.uid());$$;
create or replace function public.guild_balance_v1(p_user_id uuid)
returns bigint language sql stable security definer set search_path='' as $$
 select coalesce((select sum(amount)::bigint from public.quest_reward_payouts where user_id=p_user_id),0)
 +coalesce((select sum(amount)::bigint from public.guild_gold_grants where user_id=p_user_id),0)
 +coalesce((select sum(total_gold)::bigint from public.guild_item_sales where user_id=p_user_id),0)
 -coalesce((select sum(price_paid)::bigint from public.shop_purchases where user_id=p_user_id),0);
$$;
create or replace function public.get_my_wallet()
returns table(username text,balance bigint,is_admin boolean) language sql stable security definer set search_path='' as $$
 select coalesce((select p.username from public.guild_profiles p where p.user_id=auth.uid()),'모험가'),public.guild_balance_v1(auth.uid()),exists(select 1 from public.quest_admins a where a.user_id=auth.uid());
$$;
create or replace function public.admin_get_users()
returns table(user_id uuid,username text,balance bigint) language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return query select p.user_id,p.username,public.guild_balance_v1(p.user_id) from public.guild_profiles p order by p.username_key;end;
$$;
create or replace function public.get_shop_items()
returns table(item_id text,item_name text,description text,price_g integer,owned_quantity integer)
language sql stable security definer set search_path='' as $$
 with inv as(select * from public.guild_inventory_rows_v1(auth.uid()))
 select i.id,i.name,i.description,i.price_g,coalesce(v.quantity,0) from public.shop_items i left join inv v on v.item_id=i.id where i.active and not i.is_event order by i.price_g,i.name;
$$;
create or replace function public.guard_inventory_capacity_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare uid uuid;key text;
begin
 if tg_table_name='shop_item_uses' then
  if not(old.restored_at is null and new.restored_at is not null) then return new;end if;
 elsif tg_op='UPDATE' then if new.quantity<=old.quantity then return new;end if;
 end if;
 uid:=new.user_id;key:=new.item_id;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||uid::text,0));
 if not exists(select 1 from public.guild_inventory_rows_v1(uid) i where i.item_id=key)
 and (select count(*) from public.guild_inventory_rows_v1(uid))>=25 then
  raise exception '인벤토리 25칸이 가득 찼습니다. 사용하거나 되판 뒤 다시 시도해 주세요.' using errcode='22023';end if;
 return new;
end;
$$;
drop trigger if exists inventory_capacity_purchase on public.shop_purchases;
create trigger inventory_capacity_purchase before insert or update of quantity on public.shop_purchases for each row execute function public.guard_inventory_capacity_v1();
drop trigger if exists inventory_capacity_grant on public.shop_item_grants;
create trigger inventory_capacity_grant before insert on public.shop_item_grants for each row execute function public.guard_inventory_capacity_v1();
drop trigger if exists inventory_capacity_restore on public.shop_item_uses;
create trigger inventory_capacity_restore before update of restored_at on public.shop_item_uses for each row execute function public.guard_inventory_capacity_v1();
create or replace function public.buy_shop_item(p_item_id text,p_quantity integer)
returns text language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();price integer;cost bigint;
begin
 if uid is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 if p_quantity is null or p_quantity<1 then raise exception '수량을 확인해 주세요.' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||uid::text,0));
 select i.price_g into price from public.shop_items i where i.id=p_item_id and i.active and not i.is_event for share;
 if not found then raise exception '구매할 수 없는 아이템입니다.' using errcode='22023';end if;
 cost:=price::bigint*p_quantity;
 if public.guild_balance_v1(uid)<cost then return 'insufficient_funds';end if;
 insert into public.shop_purchases(user_id,item_id,quantity,price_paid,purchased_at) values(uid,p_item_id,p_quantity,cost,now())
 on conflict(user_id,item_id) do update set quantity=public.shop_purchases.quantity+excluded.quantity,price_paid=public.shop_purchases.price_paid+excluded.price_paid,purchased_at=now();
 return 'purchased';
end;
$$;
create or replace function public.sell_my_item_v1(p_request_id uuid,p_item_id text,p_quantity integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();owned integer;price integer;event_item boolean;previous public.guild_item_sales%rowtype;
begin
 if uid is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 if p_request_id is null or p_quantity is null or p_quantity not between 1 and 1000 then raise exception '판매 수량은 1~1000개입니다.' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('sale:'||p_request_id::text,0));
 select * into previous from public.guild_item_sales where request_id=p_request_id;
 if found then
  if previous.user_id<>uid or previous.item_id<>p_item_id or previous.quantity<>p_quantity then raise exception '다른 판매 요청 번호입니다.' using errcode='22023';end if;
  return jsonb_build_object('status','sold','quantity',previous.quantity,'gold',previous.total_gold,'balance',public.guild_balance_v1(uid));
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||uid::text,0));
 if exists(select 1 from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where m.user_id=uid and b.state='active') then raise exception '토벌 진행 중에는 아이템을 되팔 수 없습니다.' using errcode='22023';end if;
 select i.price_g/2,i.is_event into price,event_item from public.shop_items i where i.id=p_item_id for share;
 if not found or event_item or price<1 then raise exception '이벤트 아이템 또는 판매가가 없는 아이템은 되팔 수 없습니다.' using errcode='22023';end if;
 select i.quantity into owned from public.guild_inventory_rows_v1(uid) i where i.item_id=p_item_id;
 if coalesce(owned,0)<p_quantity then raise exception '보유 수량이 부족합니다.' using errcode='22023';end if;
 insert into public.guild_item_sales(request_id,user_id,item_id,quantity,unit_gold,total_gold) values(p_request_id,uid,p_item_id,p_quantity,price,price::bigint*p_quantity);
 return jsonb_build_object('status','sold','quantity',p_quantity,'gold',price::bigint*p_quantity,'balance',public.guild_balance_v1(uid));
end;
$$;
create or replace function public.get_my_profile_summary_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 return jsonb_build_object('spent_gold',coalesce((select sum(price_paid) from public.shop_purchases where user_id=auth.uid()),0),'slots_used',(select count(*) from public.guild_inventory_rows_v1(auth.uid())),'slots_total',25,
 'resale_items',(select coalesce(jsonb_agg(jsonb_build_object('item_id',i.id,'unit_gold',i.price_g/2)),'[]'::jsonb) from public.shop_items i join public.guild_inventory_rows_v1(auth.uid()) v on v.item_id=i.id where not i.is_event and i.price_g>=2));
end;
$$;
create or replace function public.admin_get_member_cards_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return(select coalesce(jsonb_agg(jsonb_build_object('user_id',p.user_id,'department',c.department,'rank',c.hunter_rank,'portrait_path',c.portrait_path)),'[]'::jsonb) from public.guild_profiles p left join public.guild_characters c on c.user_id=p.user_id);end;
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
 update public.guild_profiles set hp=least(200,hp+p_hp),mp=least(200,mp+p_mp) where user_id=any(ids);
 get diagnostics n=row_count;return jsonb_build_object('status','restored','count',n);
end;
$$;
create or replace function public.get_my_completed_quests_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 return(select coalesce(jsonb_agg(to_jsonb(t) order by t.completed_at desc),'[]'::jsonb) from(
 select q.quest_id,q.awarded_at as completed_at,coalesce((select sum(r.amount) from public.quest_reward_payouts r where r.quest_id=q.quest_id and r.user_id=auth.uid()),0) as gold
 from public.quest_limits q where q.awarded_at is not null and (exists(select 1 from public.quest_participants p where p.quest_id=q.quest_id and p.user_id=auth.uid()) or exists(select 1 from public.quest_reward_payouts r where r.quest_id=q.quest_id and r.user_id=auth.uid())) order by q.awarded_at desc limit 100)t);
end;
$$;
create or replace function public.admin_get_completed_quests_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform public.guild_require_admin_v1();return(select coalesce(jsonb_agg(to_jsonb(t) order by t.completed_at desc),'[]'::jsonb) from(
 select q.quest_id,coalesce(b.finished_at,q.awarded_at) as completed_at,coalesce(b.state,'complete') as state,
 coalesce((select sum(r.amount) from public.quest_reward_payouts r where r.quest_id=q.quest_id),0) as gold,
 coalesce((select jsonb_agg(p.username order by p.username_key) from public.quest_participants e join public.guild_profiles p on p.user_id=e.user_id where e.quest_id=q.quest_id),'[]'::jsonb) as participants
 from public.quest_limits q left join public.raid_battles b on b.quest_id=q.quest_id where q.awarded_at is not null or b.state in ('victory','defeat') order by coalesce(b.finished_at,q.awarded_at) desc limit 200)t);
end;
$$;
-- Retain resolved actions and the item-use foreign keys after roster removal.
-- All action RPCs still require an enrolled member; direct writes remain revoked.
do $$
declare r record;
begin
 for r in select conname from pg_constraint where conrelid='public.raid_actions'::regclass and contype='f' and confrelid='public.raid_members'::regclass loop
  execute format('alter table public.raid_actions drop constraint %I',r.conname);
 end loop;
 if not exists(select 1 from pg_constraint where conrelid='public.raid_actions'::regclass and conname='raid_actions_quest_history_fk') then
  alter table public.raid_actions add constraint raid_actions_quest_history_fk foreign key(quest_id) references public.raid_battles(quest_id) on delete restrict;
 end if;
 if not exists(select 1 from pg_constraint where conrelid='public.raid_actions'::regclass and conname='raid_actions_user_history_fk') then
  alter table public.raid_actions add constraint raid_actions_user_history_fk foreign key(user_id) references auth.users(id) on delete cascade;
 end if;
end;
$$;
-- Audit roster changes without erasing battle or consumption history.
create table if not exists public.raid_roster_audit(
 id bigint generated always as identity primary key,quest_id text not null references public.quest_limits(quest_id),user_id uuid not null,admin_id uuid not null,
 operation text not null,action_history jsonb not null default '[]'::jsonb,created_at timestamptz not null default now()
);
alter table public.raid_roster_audit enable row level security;revoke all on public.raid_roster_audit from public,anon,authenticated;
create or replace function public.raid_guard_join_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare closed boolean;
begin
 perform 1 from public.quest_limits q where q.quest_id=new.quest_id for update;
 if current_setting('guild.admin_roster',true)=new.quest_id and exists(select 1 from public.quest_admins a where a.user_id=auth.uid()) then return new;end if;
 select recruitment_closed into closed from public.quest_limits where quest_id=new.quest_id;
 if closed then raise exception '모집이 마감되었습니다.' using errcode='22023';end if;
 if exists(select 1 from public.raid_battles b where b.quest_id=new.quest_id and b.state<>'waiting') then raise exception '이미 시작된 토벌입니다.' using errcode='22023';end if;
 return new;
end;
$$;
create or replace function public.admin_get_raid_rosters_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return(select coalesce(jsonb_agg(jsonb_build_object('quest_id',q.quest_id,'max_members',q.max_members,'state',coalesce(b.state,'waiting'),'turn_no',coalesce(b.turn_no,1),
 'members',coalesce((select jsonb_agg(jsonb_build_object('user_id',p.user_id,'username',p.username,'hp',p.hp,'mp',p.mp) order by p.username_key) from public.quest_participants e join public.guild_profiles p on p.user_id=e.user_id where e.quest_id=q.quest_id),'[]'::jsonb)) order by q.quest_id),'[]'::jsonb)
 from public.quest_limits q left join public.raid_battles b on b.quest_id=q.quest_id where q.category='raid' and q.active and q.awarded_at is null and coalesce(b.state,'waiting') not in ('victory','defeat'));end;
$$;
create or replace function public.admin_change_raid_member_v1(p_quest_id text,p_user_id uuid,p_operation text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare q public.quest_limits%rowtype;b public.raid_battles%rowtype;person text;old_flag text;history jsonb;locked_actor record;
begin
 perform public.guild_require_admin_v1();
 if p_operation is null or p_operation not in ('add','remove') then raise exception '요청을 확인해 주세요.' using errcode='22023';end if;
 select * into q from public.quest_limits where quest_id=p_quest_id for update;
 if not found or q.category<>'raid' or not q.active or q.awarded_at is not null then raise exception '종료되었거나 없는 토벌입니다.' using errcode='22023';end if;
 select * into b from public.raid_battles where quest_id=p_quest_id for update;
 if b.state in ('victory','defeat') then raise exception '종료된 토벌의 참여자는 변경할 수 없습니다.' using errcode='22023';end if;
 select username into person from public.guild_profiles where user_id=p_user_id;
 if not found then raise exception '캐릭터를 찾을 수 없습니다.' using errcode='22023';end if;
 for locked_actor in
  select x.user_id from (select m.user_id from public.raid_members m where m.quest_id=p_quest_id
   union select e.user_id from public.quest_participants e where e.quest_id=p_quest_id union select p_user_id) x order by x.user_id
 loop
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||locked_actor.user_id::text,0));
 end loop;
 if p_operation='add' then
  if exists(select 1 from public.quest_participants where quest_id=p_quest_id and user_id=p_user_id) then return jsonb_build_object('status','unchanged');end if;
  if (select count(*) from public.quest_participants where quest_id=p_quest_id)>=q.max_members then raise exception '토벌 정원이 찼습니다.' using errcode='22023';end if;
  if exists(select 1 from public.quest_entry_blocks x where x.user_id=p_user_id and x.quest_key in ('*',p_quest_id)) then raise exception '참여가 제한된 캐릭터입니다.' using errcode='22023';end if;
  if exists(select 1 from public.raid_members m join public.raid_battles r on r.quest_id=m.quest_id where m.user_id=p_user_id and r.state='active' and r.quest_id<>p_quest_id) then raise exception '다른 토벌을 진행 중입니다.' using errcode='22023';end if;
  old_flag:=current_setting('guild.admin_roster',true);perform set_config('guild.admin_roster',p_quest_id,true);
  insert into public.quest_participants(quest_id,user_id) values(p_quest_id,p_user_id);
  perform set_config('guild.admin_roster',coalesce(old_flag,''),true);
  if b.state='active' then insert into public.raid_members(quest_id,user_id) values(p_quest_id,p_user_id) on conflict do nothing;end if;
  history:='[]'::jsonb;
 else
  if not exists(select 1 from public.quest_participants where quest_id=p_quest_id and user_id=p_user_id) then return jsonb_build_object('status','unchanged');end if;
  select coalesce(jsonb_agg(to_jsonb(a)),'[]'::jsonb) into history from public.raid_actions a where a.quest_id=p_quest_id and (a.user_id=p_user_id or (a.target_user_id=p_user_id and a.resolved_at is null));
  delete from public.raid_actions where quest_id=p_quest_id and resolved_at is null and (user_id=p_user_id or target_user_id=p_user_id);
  delete from public.raid_members where quest_id=p_quest_id and user_id=p_user_id;
  delete from public.quest_participants where quest_id=p_quest_id and user_id=p_user_id;
 end if;
 insert into public.raid_roster_audit(quest_id,user_id,admin_id,operation,action_history) values(p_quest_id,p_user_id,auth.uid(),p_operation,history);
 if b.quest_id is not null then
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(p_quest_id,b.turn_no,'roster','관리자 · '||person||case when p_operation='add' then ' 참여 추가' else ' 참여 제거 · 미처리 예약 해제' end);
  update public.raid_battles set revision=revision+1,updated_at=now() where quest_id=p_quest_id;
  if b.state='active' then perform public.raid_resolve_turn_v1(p_quest_id);end if;
 end if;
 return jsonb_build_object('status','changed');
end;
$$;
create or replace function public.admin_grant_shop_items_v2(p_user_id uuid,p_item_id text,p_quantity integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_admin uuid:=auth.uid(); v_inserted integer; v_owned bigint;
begin
 if v_admin is null or not exists(select 1 from public.quest_admins a where a.user_id=v_admin) then
  raise exception '관리자만 아이템을 지급할 수 있습니다.' using errcode='42501'; end if;
 if p_quantity is null or p_quantity<1 or p_quantity>1000 then
  raise exception '지급 수량은 1~1,000 사이의 정수로 입력해 주세요.' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||p_user_id::text,0));
 perform 1 from public.guild_profiles p where p.user_id=p_user_id for key share;
 if not found then raise exception '지급 대상을 찾을 수 없습니다.' using errcode='22023'; end if;
 perform 1 from public.shop_items i where i.id=p_item_id and (i.active or i.is_event) for share;
 if not found then raise exception '지급 가능한 아이템을 선택해 주세요.' using errcode='22023'; end if;
 insert into public.shop_item_grants(user_id,item_id,granted_by)
  select p_user_id,p_item_id,v_admin from pg_catalog.generate_series(1,p_quantity);
 get diagnostics v_inserted=row_count;
 if v_inserted<>p_quantity then raise exception '지급 수량 저장에 실패했습니다.'; end if;
 select coalesce((select i.quantity from public.guild_inventory_rows_v1(p_user_id) i where i.item_id=p_item_id),0) into v_owned;
 return jsonb_build_object('status','granted','user_id',p_user_id,'item_id',p_item_id,'quantity',v_inserted,'owned_quantity',v_owned);
end;
$$;
create or replace function public.raid_item_quantity_v2(p_user_id uuid,p_item_id text)
returns bigint language sql stable security definer set search_path='' as $$
 select coalesce((select i.quantity::bigint from public.guild_inventory_rows_v1(p_user_id) i where i.item_id=p_item_id),0);
$$;
revoke all on function public.raid_item_quantity_v2(uuid,text) from public,anon,authenticated;
-- Private ledger helpers are callable only through checked RPCs.
revoke all on function public.guild_require_admin_v1(),public.guild_inventory_rows_v1(uuid),public.guild_balance_v1(uuid),public.guard_inventory_capacity_v1() from public,anon,authenticated;
revoke all on function public.get_my_inventory(),public.get_my_wallet(),public.get_shop_items(),public.admin_get_users(),public.buy_shop_item(text,integer),public.sell_my_item_v1(uuid,text,integer),public.get_my_profile_summary_v1(),public.admin_get_member_cards_v1(),public.admin_restore_vitals_v1(uuid[],integer,integer),public.get_my_completed_quests_v1(),public.admin_get_completed_quests_v1(),public.admin_get_raid_rosters_v1(),public.admin_change_raid_member_v1(text,uuid,text) from public,anon;
grant execute on function public.get_my_inventory(),public.get_my_wallet(),public.get_shop_items(),public.admin_get_users(),public.buy_shop_item(text,integer),public.sell_my_item_v1(uuid,text,integer),public.get_my_profile_summary_v1(),public.admin_get_member_cards_v1(),public.admin_restore_vitals_v1(uuid[],integer,integer),public.get_my_completed_quests_v1(),public.admin_get_completed_quests_v1(),public.admin_get_raid_rosters_v1(),public.admin_change_raid_member_v1(text,uuid,text) to authenticated;
notify pgrst,'reload schema';
commit;
