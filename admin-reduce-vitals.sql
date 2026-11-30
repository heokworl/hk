-- HP/MP 관리자 차감. 기존 회복·행동불능·토벌 DB 설정 이후 전체 실행.
begin;
create table if not exists public.guild_vital_reductions(
 request_id uuid primary key,admin_id uuid references auth.users(id) on delete set null,
 user_ids uuid[] not null,hp_amount integer not null,mp_amount integer not null,
 result jsonb not null,created_at timestamptz not null default now()
);
alter table public.guild_vital_reductions enable row level security;
revoke all on public.guild_vital_reductions from public,anon,authenticated;
create or replace function public.admin_reduce_vitals_v1(p_request_id uuid,p_user_ids uuid[],p_hp integer,p_mp integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ids uuid[]; prior public.guild_vital_reductions%rowtype; q text; lock_user uuid; n integer; result jsonb;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or p_user_ids is null or cardinality(p_user_ids) not between 1 and 1000 or p_hp is null or p_mp is null or p_hp not between 0 and 200 or p_mp not between 0 and 200 or p_hp+p_mp=0 then raise exception '이용자와 차감량(1~200)을 확인해 주세요.' using errcode='22023';end if;
 select array_agg(distinct u order by u) into ids from unnest(p_user_ids) u where u is not null;
 if ids is null then raise exception '이용자를 선택해 주세요.' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text,0));
 select * into prior from public.guild_vital_reductions where request_id=p_request_id;
 if found then
 if prior.admin_id is distinct from auth.uid() or prior.user_ids<>ids or prior.hp_amount<>p_hp or prior.mp_amount<>p_mp then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;
 return prior.result;end if;
 -- Battle -> profile lock order matches turn resolution; serialize overlapping administrator requests.
 perform b.quest_id from public.raid_battles b where b.state='active' and exists(select 1 from public.raid_members m where m.quest_id=b.quest_id and m.user_id=any(ids)) order by b.quest_id for update;

 for lock_user in select distinct member_id from (
 select unnest(ids) member_id union
 select m.user_id from public.raid_members m join public.raid_battles b on b.quest_id=m.quest_id where b.state='active' and exists(select 1 from public.raid_members t where t.quest_id=b.quest_id and t.user_id=any(ids))
 ) members order by member_id loop
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shop:'||lock_user::text,0));
 end loop;
 perform p.user_id from public.guild_profiles p where p.user_id=any(ids) order by p.user_id for update;
 if exists(select 1 from unnest(ids) u where not exists(select 1 from public.guild_profiles p where p.user_id=u)) then raise exception '존재하지 않는 이용자가 포함되어 있습니다.' using errcode='22023';end if;
 update public.guild_profiles set hp=greatest(0,hp-p_hp),mp=greatest(0,mp-p_mp) where user_id=any(ids);
 get diagnostics n=row_count;
 -- The existing HP=0 trigger starts the 24h recovery lock. Re-evaluate dead-member turn exclusion immediately.
 for q in select b.quest_id from public.raid_battles b where b.state='active' and exists(select 1 from public.raid_members m where m.quest_id=b.quest_id and m.user_id=any(ids)) order by b.quest_id loop
 insert into public.raid_logs(quest_id,turn_no,kind,message) select quest_id,turn_no,'admin','관리자가 참여자의 HP·MP를 차감했습니다.' from public.raid_battles where quest_id=q;
 perform public.raid_resolve_turn_v1(q);
 update public.raid_battles set revision=revision+1,updated_at=now() where quest_id=q;
 end loop;
 select jsonb_build_object('status','reduced','count',n,'members',coalesce(jsonb_agg(jsonb_build_object('user_id',user_id,'hp',hp,'mp',mp,'recovery_until',recovery_until)),'[]'::jsonb)) into result from public.guild_profiles where user_id=any(ids);
 insert into public.guild_vital_reductions(request_id,admin_id,user_ids,hp_amount,mp_amount,result) values(p_request_id,auth.uid(),ids,p_hp,p_mp,result);
 return result;
end;$$;
revoke all on function public.admin_reduce_vitals_v1(uuid,uuid[],integer,integer) from public,anon,authenticated;
grant execute on function public.admin_reduce_vitals_v1(uuid,uuid[],integer,integer) to authenticated;
notify pgrst,'reload schema';
commit;
