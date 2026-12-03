begin;
create table if not exists public.guild_partner_round(id boolean primary key default true check(id),round_no bigint not null default 1);
insert into public.guild_partner_round(id) values(true) on conflict do nothing;
create table if not exists public.guild_partner_pairs(id uuid primary key default gen_random_uuid(),round_no bigint not null,created_at timestamptz not null default now());
create table if not exists public.guild_partner_members(round_no bigint not null,user_id uuid not null,pair_id uuid not null references public.guild_partner_pairs(id),snapshot jsonb not null,primary key(round_no,user_id));
alter table public.guild_partner_round enable row level security;
alter table public.guild_partner_pairs enable row level security;
alter table public.guild_partner_members enable row level security;
revoke all on public.guild_partner_round,public.guild_partner_pairs,public.guild_partner_members from public,anon,authenticated;
create or replace function public.get_my_partner_v1() returns jsonb language plpgsql security definer set search_path='' as $$
declare n bigint; pair uuid; result jsonb;
begin
 perform public.guild_require_approved_v1();
 select round_no into n from public.guild_partner_round where id;
 select pair_id into pair from public.guild_partner_members where round_no=n and user_id=auth.uid();
 select jsonb_agg(m.snapshot||jsonb_build_object('user_id',m.user_id) order by m.user_id=auth.uid() desc,m.user_id) into result from public.guild_partner_members m where m.pair_id=pair;
 return jsonb_build_object('round',n,'pair_id',pair,'members',coalesce(result,'[]'::jsonb));
end;$$;
create or replace function public.match_my_partner_v1() returns jsonb language plpgsql security definer set search_path='' as $$
declare n bigint; partner uuid; pair uuid;
begin
 perform public.guild_require_approved_v1();
 -- One transaction locks the round, reserves BOTH members, and commits the pair.
 select round_no into n from public.guild_partner_round where id for update;
 if exists(select 1 from public.guild_partner_members where round_no=n and user_id=auth.uid()) then return public.get_my_partner_v1();end if;
 if not exists(select 1 from public.guild_profiles where user_id=auth.uid()) then raise exception '회원 정보가 없습니다.';end if;
 select p.user_id into partner from public.guild_profiles p where p.user_id<>auth.uid() and public.guild_is_approved_v1(p.user_id) and not exists(select 1 from public.guild_partner_members m where m.round_no=n and m.user_id=p.user_id) order by random() limit 1;
 if partner is null then raise exception '현재 매칭 가능한 파트너가 없습니다.' using errcode='P0001';end if;
 insert into public.guild_partner_pairs(round_no) values(n) returning id into pair;
 insert into public.guild_partner_members(round_no,user_id,pair_id,snapshot)
 select n,p.user_id,pair,jsonb_build_object('name',p.username,'rank',case when c.rank_verified then c.hunter_rank end,'department',c.department,'portrait_path',c.portrait_path)
 from public.guild_profiles p left join public.guild_characters c on c.user_id=p.user_id where p.user_id in(auth.uid(),partner);
 return public.get_my_partner_v1();
end;$$;
create or replace function public.admin_reset_partners_v1() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.guild_require_admin_v1();
 update public.guild_partner_round set round_no=round_no+1 where id;
 return public.get_my_partner_v1();
end;$$;
revoke all on function public.get_my_partner_v1(),public.match_my_partner_v1(),public.admin_reset_partners_v1() from public,anon;
grant execute on function public.get_my_partner_v1(),public.match_my_partner_v1(),public.admin_reset_partners_v1() to authenticated;
notify pgrst,'reload schema';
commit;
