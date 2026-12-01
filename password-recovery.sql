-- Email-free, administrator-verified, one-time recovery for the site's ID accounts.
-- Run this whole file in Supabase SQL Editor. Logged-in password changes need no SQL.
begin;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create table if not exists public.guild_password_recovery(
 user_id uuid primary key references auth.users(id) on delete cascade,
 token_hash text not null check(length(token_hash)=64),password_version text,expires_at timestamptz not null,
 attempts smallint not null default 0 check(attempts between 0 and 10),
 issued_by uuid references auth.users(id) on delete set null,issued_at timestamptz not null default now()
);
alter table public.guild_password_recovery add column if not exists password_version text;
alter table public.guild_password_recovery enable row level security;
revoke all on public.guild_password_recovery from public,anon,authenticated;
-- Respect projects which previously installed pgcrypto in a different schema.
do $crypto_helpers$
declare ns text;
begin
 select n.nspname into ns from pg_extension e join pg_namespace n on n.oid=e.extnamespace where e.extname='pgcrypto';
 if ns is null then raise exception 'pgcrypto 확장이 필요합니다.';end if;
 execute format('create or replace function public.guild_recovery_digest_v1(p_value text) returns text language sql immutable security definer set search_path='''' as %L',format('select encode(%I.digest(p_value,''sha256''),''hex'');',ns));
 execute format('create or replace function public.guild_recovery_random_v1() returns text language sql volatile security definer set search_path='''' as %L',format('select encode(%I.gen_random_bytes(24),''hex'');',ns));
 execute format('create or replace function public.guild_recovery_password_hash_v1(p_value text) returns text language sql volatile security definer set search_path='''' as %L',format('select %I.crypt(p_value,%I.gen_salt(''bf'',10));',ns,ns));
end; $crypto_helpers$;
create or replace function public.admin_issue_password_recovery_v1(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $issue$
declare code text;deadline timestamptz:=now()+interval '30 minutes';person text;password_version text;
begin
 perform public.guild_require_admin_v1();
 if p_user_id is null then raise exception '이용자를 선택해 주세요.' using errcode='22023';end if;
 if p_user_id<>auth.uid() and exists(select 1 from public.quest_admins where user_id=p_user_id) then raise exception '다른 관리자 계정의 복구 코드는 발급할 수 없습니다.' using errcode='42501';end if;
 select coalesce(u.raw_user_meta_data->>'user_id',p.username),public.guild_recovery_digest_v1(coalesce(u.encrypted_password,'')) into person,password_version from auth.users u left join public.guild_profiles p on p.user_id=u.id where u.id=p_user_id and u.deleted_at is null and (u.banned_until is null or u.banned_until<now());
 if not found then raise exception '복구 가능한 계정을 찾을 수 없습니다.' using errcode='22023';end if;
 code:=public.guild_recovery_random_v1();
 insert into public.guild_password_recovery(user_id,token_hash,password_version,expires_at,attempts,issued_by,issued_at)
 values(p_user_id,public.guild_recovery_digest_v1(code),password_version,deadline,0,auth.uid(),now())
 on conflict(user_id) do update set token_hash=excluded.token_hash,password_version=excluded.password_version,expires_at=excluded.expires_at,attempts=0,issued_by=excluded.issued_by,issued_at=excluded.issued_at;
 -- The plaintext code is returned once, never stored in a table or user metadata.
 return jsonb_build_object('code',regexp_replace(code,'(.{6})(?=.)','\1-','g'),'expires_at',deadline,'login_id',person);
end; $issue$;
create or replace function public.guild_reset_password_with_code_v1(p_login_id text,p_code text,p_new_password text)
returns jsonb language plpgsql security definer set search_path='' as $recover$
declare uid uuid;entry public.guild_password_recovery%rowtype;code text;login text:=lower(btrim(p_login_id));expected_email text;current_hash text;
begin
 if p_new_password is null or char_length(p_new_password)<8 or octet_length(p_new_password)>72 then raise exception '비밀번호는 8자 이상, UTF-8 기준 72바이트 이하로 입력해 주세요.' using errcode='22023';end if;
 if login is null or char_length(login) not between 1 and 40 or login ~ '[[:cntrl:]]' or p_code is null or char_length(p_code)>64 then return jsonb_build_object('status','invalid');end if;
 code:=regexp_replace(lower(p_code),'[-[:space:]]','','g');
 if code !~ '^[a-f0-9]{48}$' then return jsonb_build_object('status','invalid');end if;
 expected_email:='u-'||left(public.guild_recovery_digest_v1(login),32)||'@accounts.guild.invalid';
 select id,encrypted_password into uid,current_hash from auth.users where lower(email)=expected_email and deleted_at is null and (banned_until is null or banned_until<now());
 if uid is null then return jsonb_build_object('status','invalid');end if;
 select * into entry from public.guild_password_recovery where user_id=uid for update;
 if not found or entry.expires_at<=now() or entry.attempts>=10 or entry.password_version is distinct from public.guild_recovery_digest_v1(coalesce(current_hash,'')) then return jsonb_build_object('status','invalid');end if;
 if exists(select 1 from public.quest_admins where user_id=uid) and entry.issued_by is distinct from uid then return jsonb_build_object('status','invalid');end if;
 if entry.token_hash<>public.guild_recovery_digest_v1(code) then
  update public.guild_password_recovery set attempts=attempts+1 where user_id=uid;
  -- Return instead of raising: failed-attempt counter must commit.
  return jsonb_build_object('status','invalid');
 end if;
 -- bcrypt format is the same format used by Supabase Auth. No account/profile/ledger IDs change.
 update auth.users set encrypted_password=public.guild_recovery_password_hash_v1(p_new_password),updated_at=now(),recovery_token='',recovery_sent_at=null,reauthentication_token='',reauthentication_sent_at=null where id=uid;
 -- A password recovery closes prior refresh sessions for this recovered account only.
 update auth.refresh_tokens set revoked=true where user_id::text=uid::text;
 delete from auth.sessions where user_id=uid;
 delete from public.guild_password_recovery where user_id=uid;
 return jsonb_build_object('status','reset');
end; $recover$;
revoke all on function public.guild_recovery_digest_v1(text),public.guild_recovery_random_v1(),public.guild_recovery_password_hash_v1(text) from public,anon,authenticated;
revoke all on function public.admin_issue_password_recovery_v1(uuid),public.guild_reset_password_with_code_v1(text,text,text) from public,anon,authenticated;
grant execute on function public.admin_issue_password_recovery_v1(uuid) to authenticated;
grant execute on function public.guild_reset_password_with_code_v1(text,text,text) to anon,authenticated;
notify pgrst,'reload schema';
commit;
