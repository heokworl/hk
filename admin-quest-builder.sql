-- 관리자 퀘스트 생성. 전체를 한 번에 실행하세요. 기존 보상·전투·회원 상태를 변경하지 않습니다.
begin;
alter table public.quest_limits
 add column if not exists title text,
 add column if not exists description text,
 add column if not exists client_name text,
 add column if not exists difficulty_rank text check(difficulty_rank in ('F','E','D','C','B','A','S')),
 add column if not exists estimated_time text,
 add column if not exists display_type text,
 add column if not exists created_at timestamptz not null default now(),
 add column if not exists configured_boss_name text,
 add column if not exists configured_boss_hp integer check(configured_boss_hp between 1 and 1000000),
 add column if not exists configured_boss_damage integer check(configured_boss_damage between 0 and 200),
 add column if not exists configured_player_damage integer check(configured_player_damage between 1 and 200),
 add column if not exists configured_boss_kind text check(configured_boss_kind in ('wisp','shade','guardian','beast'));
create table if not exists public.quest_creation_requests(request_id uuid primary key,admin_id uuid not null references auth.users(id),payload jsonb not null,quest_id text not null references public.quest_limits(quest_id));
alter table public.quest_creation_requests enable row level security;
revoke all on public.quest_creation_requests from public,anon,authenticated;
create or replace function public.quest_integer_v1(p jsonb,k text,lo integer,hi integer) returns integer language plpgsql immutable set search_path=public as $$
declare v text:=p->>k; n bigint;
begin
 if v is null or v !~ '^[0-9]{1,10}$' then raise exception '%: 정수를 입력해 주세요.',k using errcode='22023';end if;
 n:=v::bigint;if n<lo or n>hi then raise exception '%: %~% 범위로 입력해 주세요.',k,lo,hi using errcode='22023';end if;return n::integer;
end;$$;
create or replace function public.get_quest_catalog_v1() returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.guild_require_approved_v1();
 return (select coalesce(jsonb_agg(jsonb_build_object('id',quest_id,'title',title,'description',description,'client',client_name,'rank',difficulty_rank,'duration',estimated_time,'type',display_type,'category',category,'max',max_members,'reward_amount',reward_amount,'reward_mode',reward_mode,'test',is_test_raid) order by created_at desc,quest_id),'[]'::jsonb) from public.quest_limits where title is not null);
end;$$;
create or replace function public.admin_random_quest_draft_v1(p_category text,p_rank text,p_max_members integer,p_reward_mode text default 'per_user') returns jsonb language plpgsql security definer set search_path=public as $$
declare r integer:=array_position(array['F','E','D','C','B','A','S'],p_rank);place text;job text;kind text;boss text;hp integer; reward integer;
begin
 perform public.guild_require_admin_v1();
 if p_category is null or p_category not in ('daily','raid','event') or r is null or p_max_members is null or p_max_members not between 1 and 100 or p_reward_mode is null or p_reward_mode not in ('per_user','team_pool') then raise exception '카테고리·등급·인원·보상 방식을 확인해 주세요.';end if;
 place:=(array['폐역 지하 승강장','봉쇄된 물류 창고','도심 외곽 관측소','구도심 지하 통로','북부 방호 구역'])[1+floor(random()*5)::int];
 kind:=(array['wisp','shade','guardian','beast'])[1+floor(random()*4)::int];
 boss:=case kind when 'wisp' then '잔광 포식자' when 'shade' then '균열의 그림자' when 'guardian' then '변이 수문장' else '적안의 추적수' end;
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
 if boss is null or length(boss) not between 1 and 80 or kind is null or kind not in ('wisp','shade','guardian','beast') then raise exception '보스 이름과 형체를 입력해 주세요.';end if;
 hp:=public.quest_integer_v1(p_payload,'boss_hp',1,1000000);damage:=public.quest_integer_v1(p_payload,'boss_damage',0,200);attack:=public.quest_integer_v1(p_payload,'player_damage',1,200);
 end if;
 qid:='quest-'||gen_random_uuid()::text;
 insert into public.quest_limits(quest_id,max_members,reward_amount,reward_mode,active,category,game_version,recruitment_closed,raid_entry_enabled,is_test_raid,title,description,client_name,difficulty_rank,estimated_time,display_type,configured_boss_name,configured_boss_hp,configured_boss_damage,configured_player_damage,configured_boss_kind)
 values(qid,n,reward,mode,true,cat,1,false,false,false,btrim(p_payload->>'title'),btrim(p_payload->>'description'),btrim(p_payload->>'client'),rank,btrim(p_payload->>'duration'),case cat when 'raid' then '토벌 의뢰' when 'event' then '이벤트 의뢰' else '일반 의뢰' end,boss,hp,damage,attack,kind);
 insert into public.quest_creation_requests values(p_request_id,auth.uid(),p_payload,qid);
 return jsonb_build_object('quest_id',qid);
end;$$;
create or replace function public.raid_configure_quest_boss_v1() returns trigger language plpgsql security definer set search_path=public as $$
declare q public.quest_limits%rowtype;
begin
 select * into q from public.quest_limits where quest_id=new.quest_id;
 if q.configured_boss_hp is not null and not q.is_test_raid then
 new.boss_name:=q.configured_boss_name;new.boss_max_hp:=q.configured_boss_hp;new.boss_hp:=q.configured_boss_hp;new.boss_damage:=q.configured_boss_damage;new.player_damage:=q.configured_player_damage;new.boss_kind:=q.configured_boss_kind;
 end if;return new;
end;$$;
drop trigger if exists raid_configure_quest_boss on public.raid_battles;
create trigger raid_configure_quest_boss before insert on public.raid_battles for each row execute function public.raid_configure_quest_boss_v1();
revoke all on function public.quest_integer_v1(jsonb,text,integer,integer),public.raid_configure_quest_boss_v1(),public.get_quest_catalog_v1(),public.admin_random_quest_draft_v1(text,text,integer,text),public.admin_create_quest_v1(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.get_quest_catalog_v1(),public.admin_random_quest_draft_v1(text,text,integer,text),public.admin_create_quest_v1(uuid,jsonb) to authenticated;
update public.quest_limits set title=coalesce(title,'폐쇄 승강장 잔류체 토벌'),description=coalesce(description,'폐쇄된 승강장에서 감지된 잔류체를 단독으로 제거하세요. HP 40~60의 무작위 보스가 생성됩니다. 관리자 모집 마감과 입장 활성화 후 입장할 수 있습니다.'),client_name=coalesce(client_name,'훈련관리실'),difficulty_rank=coalesce(difficulty_rank,'F'),estimated_time=coalesce(estimated_time,'약 3분'),display_type=coalesce(display_type,'토벌 의뢰 · 1인 테스트') where quest_id='test_raid_solo_v2';
update public.quest_limits set title=coalesce(title,'지하 보관고 균열 봉쇄'),description=coalesce(description,'지하 보관고의 소형 균열에서 출현한 마물을 단독으로 제압하세요. HP 60~80의 무작위 보스가 생성됩니다. 관리자 모집 마감과 입장 활성화 후 입장할 수 있습니다.'),client_name=coalesce(client_name,'훈련관리실'),difficulty_rank=coalesce(difficulty_rank,'F'),estimated_time=coalesce(estimated_time,'약 3분'),display_type=coalesce(display_type,'토벌 의뢰 · 1인 테스트') where quest_id='test_raid_solo_v3';
update public.quest_limits set title=coalesce(title,'폐역 7번 게이트 사전 정찰'),description=coalesce(description,'도심 외곽 폐역에 열린 7번 게이트에서 불규칙한 마력 파동이 감지됐습니다. 공략팀 투입 전 출입구와 내부 지형, 마물 흔적을 확인하고 관측국에 기록을 전달해 주세요.'),client_name=coalesce(client_name,'관측국 제2과'),difficulty_rank=coalesce(difficulty_rank,'E'),estimated_time=coalesce(estimated_time,'약 2시간'),display_type=coalesce(display_type,'정찰 의뢰 · 청룡') where quest_id='station_scout';
update public.quest_limits set title=coalesce(title,'끊긴 구조 신호 추적'),description=coalesce(description,'저등급 던전 공략 중이던 민간 허가팀의 구조 신호가 끊겼습니다. 마지막 좌표를 따라 생존자를 찾아 안전 구역까지 이송하고, 부상자는 의료동 구조팀에 인계해 주세요.'),client_name=coalesce(client_name,'구조의료부 상황실'),difficulty_rank=coalesce(difficulty_rank,'D'),estimated_time=coalesce(estimated_time,'약 3시간'),display_type=coalesce(display_type,'구조 의뢰 · 백호') where quest_id='rescue_signal';
update public.quest_limits set title=coalesce(title,'마석 수송대 야간 호위'),description=coalesce(description,'회수한 마석을 본부 보관동으로 옮기는 수송대가 외곽 순환로를 통과합니다. 야간 이동 중 수송차량을 호위하고, 주변 게이트 잔류 반응을 경계해 주세요.'),client_name=coalesce(client_name,'지원보급부'),difficulty_rank=coalesce(difficulty_rank,'E'),estimated_time=coalesce(estimated_time,'약 3시간'),display_type=coalesce(display_type,'호위 의뢰 · 현무') where quest_id='mana_transport';
update public.quest_limits set title=coalesce(title,'격리동 잔류 마물 소탕'),description=coalesce(description,'훈련동 지하 격리실의 보강벽이 손상되어 소형 마물 몇 마리가 통제 구역 안으로 빠져나왔습니다. 방재실의 봉쇄 확인을 받은 뒤 구역을 수색하고 잔류 개체를 제거해 주세요.'),client_name=coalesce(client_name,'본부 방재실'),difficulty_rank=coalesce(difficulty_rank,'C'),estimated_time=coalesce(estimated_time,'약 2시간'),display_type=coalesce(display_type,'토벌 의뢰 · 격리 구역') where quest_id='quarantine_clear';
update public.quest_limits set title=coalesce(title,'천호 본부 외곽 야간 순찰'),description=coalesce(description,'최근 본부 외곽 담장 주변에서 정체불명의 흔적이 발견됐습니다. 지정된 순찰 경로를 돌며 방호 장치와 출입 기록을 확인하고, 이상 징후를 경비대에 보고해 주세요.'),client_name=coalesce(client_name,'본부 경비대'),difficulty_rank=coalesce(difficulty_rank,'F'),estimated_time=coalesce(estimated_time,'약 1시간'),display_type=coalesce(display_type,'정기 임무 · 본부 방호') where quest_id='night_patrol';
update public.quest_limits set title=coalesce(title,'1인 시험 게이트'),description=coalesce(description,'1인용 전투 테스트입니다. 입장 시 HP 40~80의 무작위 보스가 생성됩니다. 관리자 모집 마감과 입장 활성화 후 공략할 수 있습니다.'),client_name=coalesce(client_name,'훈련관리실'),difficulty_rank=coalesce(difficulty_rank,'F'),estimated_time=coalesce(estimated_time,'약 3분'),display_type=coalesce(display_type,'토벌 의뢰 · 1인 테스트') where quest_id='test_raid_solo_v1';
update public.quest_limits set title=coalesce(title,'2인 협동 시험 게이트'),description=coalesce(description,'2인용 협동 전투 테스트입니다. 두 명이 참여하면 공략을 시작할 수 있습니다. HP 60~100의 무작위 보스를 상대로 턴 행동과 아이템 사용을 확인하세요.'),client_name=coalesce(client_name,'훈련관리실'),difficulty_rank=coalesce(difficulty_rank,'F'),estimated_time=coalesce(estimated_time,'약 3분'),display_type=coalesce(display_type,'토벌 의뢰 · 2인 테스트') where quest_id='test_raid_duo_v1';
notify pgrst,'reload schema';
commit;
