-- 천호: 관리자 전용 헌터 정보·칭호와 보스 도감 통합 업데이트
-- 기존 캐릭터/회원 승인/퀘스트 생성 SQL 이후 전체 실행하세요.
begin;
create table if not exists public.guild_feature_migrations(id text primary key,applied_at timestamptz not null default now(),snapshot jsonb);
alter table public.guild_feature_migrations enable row level security;
revoke all on public.guild_feature_migrations from public,anon,authenticated;
alter table public.guild_characters add column if not exists rank_verified boolean not null default false;
alter table public.guild_titles add column if not exists requires_grant boolean not null default true;
create table if not exists public.guild_title_icons(id text primary key,label text not null);
insert into public.guild_title_icons(id,label) values ('star','별'),('target','표적'),('gate','게이트'),('cross','수호'),('moon','달'),('crown','왕관'),('sword','검'),('shield','방패'),('flame','불꽃'),('bolt','번개'),('wing','날개'),('eye','감시'),('laurel','월계'),('diamond','수정'),('skull','해골'),('heart','생명'),('book','기록'),('compass','나침반'),('sun','태양'),('snow','서리'),('anchor','닻'),('key','열쇠'),('torch','횃불'),('mountain','산맥'),('wolf','늑대'),('dragon','용'),('lotus','연꽃'),('hourglass','모래시계'),('ribbon','훈장'),('spark','균열'),('feather','깃털'),('paw','발자국') on conflict(id) do nothing;
create table if not exists public.guild_title_grants(user_id uuid references public.guild_profiles(user_id) on delete cascade,title_id text references public.guild_titles(id),granted_by uuid references auth.users(id) on delete set null,granted_at timestamptz not null default now(),primary key(user_id,title_id));
create table if not exists public.guild_identity_requests(request_id uuid primary key,actor_id uuid references auth.users(id) on delete set null,operation text not null,payload jsonb not null,result jsonb not null,created_at timestamptz not null default now());
alter table public.guild_title_icons enable row level security;alter table public.guild_title_grants enable row level security;alter table public.guild_identity_requests enable row level security;
revoke all on public.guild_title_icons,public.guild_title_grants,public.guild_identity_requests from public,anon,authenticated;
-- Exactly-once revocation requested by the guild owner; snapshot remains private.
do $$begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('guild-identity-reset-v1',0));
 if not exists(select 1 from public.guild_feature_migrations where id='admin-hunter-identity-v1') then
  insert into public.guild_feature_migrations(id,snapshot) select 'admin-hunter-identity-v1',jsonb_build_object('equipped',(select jsonb_agg(to_jsonb(c)) from public.guild_characters c),'grants',(select jsonb_agg(to_jsonb(g)) from public.guild_title_grants g));
  update public.guild_characters set title_id=null,version=version+1,updated_at=now() where title_id is not null;
  delete from public.guild_title_grants;
  update public.guild_titles set requires_grant=true;
 end if;
end;$$;
create or replace function public.guild_guard_identity_v1() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if (tg_op='INSERT' and (new.hunter_rank is not null or new.department is not null or new.rank_verified))
 or (tg_op='UPDATE' and (new.hunter_rank is distinct from old.hunter_rank or new.department is distinct from old.department or new.rank_verified is distinct from old.rank_verified)) then
  if current_setting('guild.identity_admin',true) is distinct from '1' then raise exception '헌터 등급과 부서는 관리자만 변경할 수 있습니다.' using errcode='42501';end if;
  perform public.guild_require_admin_v1();
 end if;
 return new;
end;$$;
drop trigger if exists guild_guard_identity on public.guild_characters;
create trigger guild_guard_identity before insert or update of hunter_rank,department,rank_verified on public.guild_characters for each row execute function public.guild_guard_identity_v1();
create or replace function public.guild_guard_title_v1() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.title_id is not null and not exists(select 1 from public.guild_title_grants g join public.guild_titles t on t.id=g.title_id where g.user_id=new.user_id and g.title_id=new.title_id and t.active) then raise exception '부여받은 칭호만 선택할 수 있습니다.' using errcode='42501';end if;return new;
end;$$;
drop trigger if exists guild_guard_title on public.guild_characters;
create trigger guild_guard_title before insert or update of title_id on public.guild_characters for each row execute function public.guild_guard_title_v1();
create or replace function public.get_my_character_v1() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.guild_characters%rowtype;
begin
 if auth.uid() is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 select * into c from public.guild_characters where user_id=auth.uid();
 return jsonb_build_object('department',c.department,'rank',case when c.rank_verified then c.hunter_rank end,'rank_verified',coalesce(c.rank_verified,false),'portrait_path',c.portrait_path,'title_id',c.title_id,'version',coalesce(c.version,0),'credential_id',upper(left(replace(auth.uid()::text,'-',''),8)),
 'titles',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'label',t.label,'emblem',t.emblem,'description',t.description) order by g.granted_at desc,t.label),'[]'::jsonb) from public.guild_title_grants g join public.guild_titles t on t.id=g.title_id where g.user_id=auth.uid() and t.active));
end;$$;
create or replace function public.save_my_character_v1(p_department text,p_rank text,p_title_id text,p_portrait_path text,p_version bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();c public.guild_characters%rowtype;v bigint;
begin
 if uid is null then raise exception '로그인이 필요합니다.' using errcode='28000';end if;
 if p_version is null or p_version<0 then raise exception '캐릭터 버전을 확인해 주세요.' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('character:'||uid::text,0));
 insert into public.guild_characters(user_id) values(uid) on conflict(user_id) do nothing;
 select * into c from public.guild_characters where user_id=uid;
 if (p_department is not null and p_department is distinct from c.department) or (p_rank is not null and (not c.rank_verified or p_rank is distinct from c.hunter_rank)) then raise exception '헌터 등급과 부서는 관리자만 변경할 수 있습니다.' using errcode='42501';end if;
 if p_title_id is not null and not exists(select 1 from public.guild_title_grants g join public.guild_titles t on t.id=g.title_id where g.user_id=uid and g.title_id=p_title_id and t.active) then raise exception '부여받은 칭호만 선택할 수 있습니다.' using errcode='42501';end if;
 if p_portrait_path is not null and (char_length(p_portrait_path)>150 or split_part(p_portrait_path,'/',1)<>uid::text or p_portrait_path !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.]webp$' or not exists(select 1 from storage.objects o where o.bucket_id='character-portraits' and o.name=p_portrait_path)) then raise exception '본인 계정으로 업로드한 이미지만 선택할 수 있습니다.' using errcode='42501';end if;
 update public.guild_characters set title_id=p_title_id,portrait_path=p_portrait_path,version=version+1,updated_at=now() where user_id=uid and version=p_version returning version into v;
 if not found then raise exception '다른 창에서 캐릭터가 수정되었습니다. 다시 불러온 뒤 저장해 주세요.' using errcode='40001';end if;
 return public.get_my_character_v1();
end;$$;
create or replace function public.admin_get_member_cards_v1() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin perform public.guild_require_admin_v1();return(select coalesce(jsonb_agg(jsonb_build_object('user_id',p.user_id,'department',c.department,'rank',case when c.rank_verified then c.hunter_rank end,'portrait_path',c.portrait_path)),'[]'::jsonb) from public.guild_profiles p left join public.guild_characters c on c.user_id=p.user_id);end;$$;
create or replace function public.admin_get_hunter_workspace_v1() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform public.guild_require_admin_v1();
 return jsonb_build_object('titles',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'label',label,'description',description,'emblem',emblem) order by label),'[]'::jsonb) from public.guild_titles where active),
 'members',(select coalesce(jsonb_agg(jsonb_build_object('user_id',p.user_id,'username',p.username,'rank',case when c.rank_verified then c.hunter_rank end,'department',c.department,'title_id',c.title_id,'granted_title_ids',(select coalesce(jsonb_agg(g.title_id),'[]'::jsonb) from public.guild_title_grants g where g.user_id=p.user_id)) order by p.username_key),'[]'::jsonb) from public.guild_profiles p left join public.guild_characters c on c.user_id=p.user_id));
end;$$;
create or replace function public.admin_create_title_v1(p_request_id uuid,p_label text,p_emblem text,p_description text) returns jsonb language plpgsql security definer set search_path='' as $$
declare prior public.guild_identity_requests%rowtype;payload jsonb;result jsonb;label_text text:=regexp_replace(btrim(p_label),'[[:space:]]+',' ','g');description_text text:=btrim(coalesce(p_description,''));new_id text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or label_text is null or char_length(label_text) not between 1 and 32 or p_label ~ '[[:cntrl:]]' or char_length(description_text)>240 or not exists(select 1 from public.guild_title_icons where id=p_emblem) then raise exception '칭호 이름(1~32자)·아이콘·설명(240자 이하)을 확인해 주세요.' using errcode='22023';end if;
 payload:=jsonb_build_object('label',label_text,'emblem',p_emblem,'description',description_text);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('identity-request:'||p_request_id::text,0));
 select * into prior from public.guild_identity_requests where request_id=p_request_id;
 if found then if prior.actor_id is distinct from auth.uid() or prior.operation<>'create' or prior.payload<>payload then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return prior.result;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('title-name:'||lower(label_text),0));
 if exists(select 1 from public.guild_titles where lower(regexp_replace(btrim(label),'[[:space:]]+',' ','g'))=lower(label_text)) then raise exception '이미 같은 이름의 칭호가 있습니다.' using errcode='23505';end if;
 new_id:='title-'||gen_random_uuid()::text;
 insert into public.guild_titles(id,label,emblem,description,requires_grant) values(new_id,label_text,p_emblem,description_text,true);
 result:=jsonb_build_object('title_id',new_id,'label',label_text,'emblem',p_emblem);
 insert into public.guild_identity_requests(request_id,actor_id,operation,payload,result) values(p_request_id,auth.uid(),'create',payload,result);return result;
end;$$;
create or replace function public.admin_grant_title_v1(p_request_id uuid,p_user_id uuid,p_title_id text,p_equip boolean default true) returns jsonb language plpgsql security definer set search_path='' as $$
declare prior public.guild_identity_requests%rowtype;payload jsonb;result jsonb;label_text text;person text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or p_user_id is null or p_title_id is null or p_equip is null then raise exception '캐릭터와 칭호를 선택해 주세요.' using errcode='22023';end if;
 payload:=jsonb_build_object('user_id',p_user_id,'title_id',p_title_id,'equip',p_equip);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('identity-request:'||p_request_id::text,0));
 select * into prior from public.guild_identity_requests where request_id=p_request_id;
 if found then if prior.actor_id is distinct from auth.uid() or prior.operation<>'grant' or prior.payload<>payload then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return prior.result;end if;
 select label into label_text from public.guild_titles where id=p_title_id and active;if not found then raise exception '선택할 수 없는 칭호입니다.';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('character:'||p_user_id::text,0));
 select username into person from public.guild_profiles where user_id=p_user_id;if not found then raise exception '존재하지 않는 캐릭터입니다.';end if;
 insert into public.guild_title_grants(user_id,title_id,granted_by) values(p_user_id,p_title_id,auth.uid()) on conflict(user_id,title_id) do nothing;
 insert into public.guild_characters(user_id) values(p_user_id) on conflict(user_id) do nothing;
 if p_equip then update public.guild_characters set title_id=p_title_id,version=version+1,updated_at=now() where user_id=p_user_id and title_id is distinct from p_title_id;end if;
 result:=jsonb_build_object('status','granted','user_id',p_user_id,'username',person,'label',label_text,'title_id',p_title_id,'equipped',p_equip);
 insert into public.guild_identity_requests(request_id,actor_id,operation,payload,result) values(p_request_id,auth.uid(),'grant',payload,result);return result;
end;$$;
create or replace function public.admin_set_hunter_identity_v1(p_request_id uuid,p_user_id uuid,p_rank text,p_department text) returns jsonb language plpgsql security definer set search_path='' as $$
declare prior public.guild_identity_requests%rowtype;payload jsonb;result jsonb;old_flag text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or p_user_id is null or (p_rank is not null and p_rank not in ('S','A','B','C','D','E','F')) or (p_department is not null and p_department not in ('azure','white','black')) then raise exception '이용자·등급·부서를 확인해 주세요.' using errcode='22023';end if;
 payload:=jsonb_build_object('user_id',p_user_id,'rank',p_rank,'department',p_department);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('identity-request:'||p_request_id::text,0));
 select * into prior from public.guild_identity_requests where request_id=p_request_id;
 if found then if prior.actor_id is distinct from auth.uid() or prior.operation<>'identity' or prior.payload<>payload then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return prior.result;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('character:'||p_user_id::text,0));
 if not exists(select 1 from public.guild_profiles where user_id=p_user_id) then raise exception '존재하지 않는 캐릭터입니다.';end if;
 insert into public.guild_characters(user_id) values(p_user_id) on conflict(user_id) do nothing;
 old_flag:=current_setting('guild.identity_admin',true);perform set_config('guild.identity_admin','1',true);
 update public.guild_characters set hunter_rank=p_rank,rank_verified=(p_rank is not null),department=p_department,version=version+1,updated_at=now() where user_id=p_user_id and (hunter_rank is distinct from p_rank or rank_verified is distinct from (p_rank is not null) or department is distinct from p_department);
 perform set_config('guild.identity_admin',coalesce(old_flag,''),true);
 result:=jsonb_build_object('user_id',p_user_id,'rank',p_rank,'department',p_department);
 insert into public.guild_identity_requests(request_id,actor_id,operation,payload,result) values(p_request_id,auth.uid(),'identity',payload,result);return result;
end;$$;
revoke all on function public.guild_guard_identity_v1(),public.guild_guard_title_v1(),public.get_my_character_v1(),public.save_my_character_v1(text,text,text,text,bigint),public.admin_get_member_cards_v1(),public.admin_get_hunter_workspace_v1(),public.admin_create_title_v1(uuid,text,text,text),public.admin_grant_title_v1(uuid,uuid,text,boolean),public.admin_set_hunter_identity_v1(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.get_my_character_v1(),public.save_my_character_v1(text,text,text,text,bigint),public.admin_get_member_cards_v1(),public.admin_get_hunter_workspace_v1(),public.admin_create_title_v1(uuid,text,text,text),public.admin_grant_title_v1(uuid,uuid,text,boolean),public.admin_set_hunter_identity_v1(uuid,uuid,text,text) to authenticated;

-- Boss shapes are a DB-validated catalogue used by both manual and random generation.
create table if not exists public.guild_boss_designs(id text primary key,label text not null,family text not null);
insert into public.guild_boss_designs values ('wisp','균열 정령','마력체'),('shade','공허 망령','망령'),('guardian','흑철 수문장','골렘'),('beast','적안 마수','마수'),('wyvern','잿빛 와이번','비룡'),('arachnid','혈안 거미','절지종'),('serpent','심연 독사','파충종'),('reaper','균열 사신','이형'),('sentinel','타락 기사','갑주종'),('crystal','마정 군체','결정종'),('drake','뿔왕 드레이크','용종'),('colossus','붕괴 거인','거인종') on conflict(id) do update set label=excluded.label,family=excluded.family;
alter table public.guild_boss_designs enable row level security;revoke all on public.guild_boss_designs from public,anon,authenticated;
alter table public.quest_limits drop constraint if exists quest_limits_configured_boss_kind_check;
alter table public.quest_limits add constraint quest_limits_configured_boss_kind_check check(configured_boss_kind in ('wisp','shade','guardian','beast','wyvern','arachnid','serpent','reaper','sentinel','crystal','drake','colossus'));
create or replace function public.admin_random_quest_draft_v1(p_category text,p_rank text,p_max_members integer,p_reward_mode text default 'per_user') returns jsonb language plpgsql security definer set search_path=public as $$
declare r integer:=array_position(array['F','E','D','C','B','A','S'],p_rank);place text;job text;kind text;boss text;hp integer; reward integer;
begin
 perform public.guild_require_admin_v1();
 if p_category is null or p_category not in ('daily','raid','event') or r is null or p_max_members is null or p_max_members not between 1 and 100 or p_reward_mode is null or p_reward_mode not in ('per_user','team_pool') then raise exception '카테고리·등급·인원·보상 방식을 확인해 주세요.';end if;
 place:=(array['폐역 지하 승강장','봉쇄된 물류 창고','도심 외곽 관측소','구도심 지하 통로','북부 방호 구역'])[1+floor(random()*5)::int];
 select id,label into kind,boss from public.guild_boss_designs order by random() limit 1;
 job:=case p_category when 'raid' then boss||' 토벌' when 'event' then (array['합동 구조 훈련','마력 표본 회수 행사','길드 방재 모의훈련'])[1+floor(random()*3)::int] else (array['방호 장치 점검','관측 기록 회수','보급품 이송 지원','잔류 마력 조사'])[1+floor(random()*4)::int] end;
 hp:=greatest(1,round((array[40,60,80,100,140,180,220])[r]*ceil(p_max_members/2.0)*(0.8+random()*0.4))::int);
 reward:=(array[80,120,160,220,300,420,600])[r]*case when p_reward_mode='team_pool' then p_max_members else 1 end;
 return jsonb_build_object('category',p_category,'rank',p_rank,'max_members',p_max_members,'reward_mode',p_reward_mode,'title',place||' · '||job,'description',place||'에서 '||job||' 임무를 수행해 주세요. 현장 안전을 확보하고 임무 결과를 길드 관리국에 보고하세요.','client','천호 길드 관리국','duration','약 '||(10+r*5)||'분','reward_amount',reward,'boss_name',case when p_category='raid' then boss end,'boss_hp',case when p_category='raid' then hp end,'boss_damage',(array[3,4,6,8,10,12,14])[r],'player_damage',20,'boss_kind',kind);
end;$$;
create or replace function public.admin_create_quest_v1(p_request_id uuid,p_payload jsonb) returns jsonb language plpgsql security definer set search_path=public as $$
declare old public.quest_creation_requests%rowtype; qid text; cat text:=p_payload->>'category';rank text:=p_payload->>'rank';mode text:=p_payload->>'reward_mode'; n integer;reward integer;hp integer;damage integer;attack integer;boss text;kind text;k text;
begin
 perform public.guild_require_admin_v1();
 if p_request_id is null or jsonb_typeof(p_payload) is distinct from 'object' then raise exception '생성 요청이 올바르지 않습니다.';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into old from public.quest_creation_requests where request_id=p_request_id;
 if found then if old.admin_id<>auth.uid() or old.payload<>p_payload then raise exception '다른 내용에 사용된 요청 번호입니다.';end if;return jsonb_build_object('quest_id',old.quest_id);end if;
 if cat is null or cat not in ('daily','raid','event') or rank is null or rank not in ('F','E','D','C','B','A','S') or mode is null or mode not in ('per_user','team_pool') then raise exception '카테고리·등급·보상 방식을 선택해 주세요.';end if;
 foreach k in array array['title','description','client','duration'] loop
 if jsonb_typeof(p_payload->k) is distinct from 'string' or length(btrim(p_payload->>k))<1 or length(p_payload->>k)>(case k when 'title' then 120 when 'description' then 2000 when 'client' then 80 else 40 end) then raise exception '%: 필수 입력 또는 글자 수를 확인해 주세요.',k;end if;end loop;
 n:=public.quest_integer_v1(p_payload,'max_members',1,100);reward:=public.quest_integer_v1(p_payload,'reward_amount',0,1000000);
 if cat='raid' then
 boss:=btrim(p_payload->>'boss_name');kind:=p_payload->>'boss_kind';
 if boss is null or length(boss) not between 1 and 80 or kind is null or not exists(select 1 from public.guild_boss_designs d where d.id=kind) then raise exception '보스 이름과 형체를 입력해 주세요.';end if;
 hp:=public.quest_integer_v1(p_payload,'boss_hp',1,1000000);damage:=public.quest_integer_v1(p_payload,'boss_damage',0,200);attack:=public.quest_integer_v1(p_payload,'player_damage',1,200);
 end if;
 qid:='quest-'||gen_random_uuid()::text;
 insert into public.quest_limits(quest_id,max_members,reward_amount,reward_mode,active,category,game_version,recruitment_closed,raid_entry_enabled,is_test_raid,title,description,client_name,difficulty_rank,estimated_time,display_type,configured_boss_name,configured_boss_hp,configured_boss_damage,configured_player_damage,configured_boss_kind)
 values(qid,n,reward,mode,true,cat,1,false,false,false,btrim(p_payload->>'title'),btrim(p_payload->>'description'),btrim(p_payload->>'client'),rank,btrim(p_payload->>'duration'),case cat when 'raid' then '토벌 의뢰' when 'event' then '이벤트 의뢰' else '일반 의뢰' end,boss,hp,damage,attack,kind);
 insert into public.quest_creation_requests values(p_request_id,auth.uid(),p_payload,qid);
 return jsonb_build_object('quest_id',qid);
end;$$;
create or replace function public.raid_spawn_test_boss_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare q public.quest_limits%rowtype; species record; rolled_hp integer;
begin
 select * into q from public.quest_limits where quest_id=new.quest_id;
 if q.is_test_raid then
  select d.id as kind,d.label as name into species from public.guild_boss_designs d order by random() limit 1;
  rolled_hp:=q.test_boss_min_hp+floor(random()*(q.test_boss_max_hp-q.test_boss_min_hp+1))::integer;
  new.boss_kind:=species.kind;new.boss_name:=species.name;new.boss_max_hp:=rolled_hp;new.boss_hp:=rolled_hp;
 end if;
 return new;
end;
$$;
revoke all on function public.admin_random_quest_draft_v1(text,text,integer,text),public.admin_create_quest_v1(uuid,jsonb),public.raid_spawn_test_boss_v1() from public,anon,authenticated;
grant execute on function public.admin_random_quest_draft_v1(text,text,integer,text),public.admin_create_quest_v1(uuid,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
