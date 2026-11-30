-- 시작한 토벌의 전원 송환 → 실패. 실패 의뢰는 한국 시간 다음 자정부터 숨깁니다.
-- 기존 회원 승인·토벌·퀘스트 생성 DB 설정 이후 전체 실행하세요.
begin;
alter table public.quest_limits add column if not exists failure_hide_at timestamptz;
create index if not exists quest_failed_hide_due on public.quest_limits(failure_hide_at) where failure_hide_at is not null and active;
create or replace function public.raid_mark_failure_v1()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.state='defeat' then
  new.finished_at:=coalesce(new.finished_at,now());
  update public.quest_limits set recruitment_closed=true,raid_entry_enabled=false,
   failure_hide_at=coalesce(failure_hide_at,((new.finished_at at time zone 'Asia/Seoul')::date+1)::timestamp at time zone 'Asia/Seoul')
   where quest_id=new.quest_id;
  update public.raid_actions set resolved_at=now() where quest_id=new.quest_id and resolved_at is null;
 end if;
 return new;
end;$$;
drop trigger if exists raid_mark_failure on public.raid_battles;
create trigger raid_mark_failure before insert or update of state on public.raid_battles for each row when(new.state='defeat') execute function public.raid_mark_failure_v1();
create or replace function public.raid_fail_empty_roster_v1()
returns trigger language plpgsql security definer set search_path='' as $$
declare b public.raid_battles%rowtype;
begin
 select * into b from public.raid_battles where quest_id=old.quest_id for update;
 if b.state='active' and not exists(select 1 from public.raid_members where quest_id=old.quest_id) then
  update public.raid_battles set state='defeat',finished_at=now(),revision=revision+1,updated_at=now() where quest_id=old.quest_id and state='active';
  insert into public.raid_logs(quest_id,turn_no,kind,message) values(old.quest_id,b.turn_no,'defeat','참여자 전원이 송환되어 토벌에 실패했습니다. 이 의뢰는 자정 이후 목록에서 숨겨집니다.');
 end if;return old;
end;$$;
drop trigger if exists raid_fail_empty_roster on public.raid_members;
create trigger raid_fail_empty_roster after delete on public.raid_members for each row execute function public.raid_fail_empty_roster_v1();
-- Repair previously orphaned active battles without reopening or resetting any battle.
with repaired as (
 update public.raid_battles b set state='defeat',finished_at=now(),revision=revision+1,updated_at=now()
 where b.state='active' and not exists(select 1 from public.raid_members m where m.quest_id=b.quest_id)
 returning b.quest_id,b.turn_no
)
insert into public.raid_logs(quest_id,turn_no,kind,message) select quest_id,turn_no,'defeat','남은 토벌 참여자가 없어 실패로 종료했습니다. 이 의뢰는 자정 이후 목록에서 숨겨집니다.' from repaired;
-- Include existing failures; replaying this migration never extends their visibility.
update public.quest_limits q set recruitment_closed=true,raid_entry_enabled=false,
 failure_hide_at=coalesce(q.failure_hide_at,((coalesce(b.finished_at,now()) at time zone 'Asia/Seoul')::date+1)::timestamp at time zone 'Asia/Seoul')
 from public.raid_battles b where b.quest_id=q.quest_id and b.state='defeat';
create or replace function public.archive_failed_raids_v1()
returns integer language plpgsql security definer set search_path='' as $$
declare n integer;
begin
 update public.quest_limits set active=false,archived_at=coalesce(archived_at,failure_hide_at)
 where failure_hide_at<=now() and (active or archived_at is null);
 get diagnostics n=row_count;return n;
end;$$;
create or replace function public.get_visible_quests_v1()
returns table(quest_id text) language plpgsql stable security definer set search_path='' as $$
begin
 perform public.guild_require_approved_v1();
 return query select q.quest_id from public.quest_limits q where q.active and q.awarded_at is null and q.archived_at is null and (q.failure_hide_at is null or q.failure_hide_at>now());
end;$$;
create or replace function public.get_quest_catalog_v1()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform public.guild_require_approved_v1();
 return(select coalesce(jsonb_agg(jsonb_build_object('id',q.quest_id,'title',q.title,'description',q.description,'client',q.client_name,'rank',q.difficulty_rank,'duration',q.estimated_time,'type',q.display_type,'category',q.category,'max',q.max_members,'reward_amount',q.reward_amount,'reward_mode',q.reward_mode,'test',q.is_test_raid,'battle_state',b.state,'failure_hide_at',q.failure_hide_at,'server_time',now()) order by q.created_at desc,q.quest_id),'[]'::jsonb) from public.quest_limits q left join public.raid_battles b on b.quest_id=q.quest_id where q.title is not null);
end;$$;
revoke all on function public.raid_mark_failure_v1(),public.raid_fail_empty_roster_v1(),public.archive_failed_raids_v1(),public.get_visible_quests_v1(),public.get_quest_catalog_v1() from public,anon,authenticated;
grant execute on function public.get_visible_quests_v1(),public.get_quest_catalog_v1() to authenticated;
select public.archive_failed_raids_v1();
-- Visibility queries enforce midnight even between scheduled archive runs.
do $$
begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('cheonho-failed-raid-archive','* * * * *','select public.archive_failed_raids_v1();');
 end if;
end;$$;
notify pgrst,'reload schema';
commit;
