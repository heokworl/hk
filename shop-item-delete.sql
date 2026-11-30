-- 관리자 상점 상품 삭제(판매 종료). 구매/지급/사용/보유/복구 기록은 삭제하지 않습니다.
begin;
alter table public.shop_items
 add column if not exists archived_at timestamptz,
 add column if not exists archived_by uuid references auth.users(id) on delete set null;
create or replace function public.guild_keep_shop_archived_v1()
returns trigger language plpgsql set search_path='' as $$
begin if new.archived_at is not null then new.active:=false;end if;return new;end;$$;
drop trigger if exists guild_keep_shop_archived on public.shop_items;
create trigger guild_keep_shop_archived before insert or update on public.shop_items for each row execute function public.guild_keep_shop_archived_v1();
revoke all on function public.guild_keep_shop_archived_v1() from public,anon,authenticated;
create or replace function public.admin_archive_shop_item_v1(p_item_id text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare item public.shop_items%rowtype;already boolean;
begin
 perform public.guild_require_admin_v1();
 if p_item_id is null or btrim(p_item_id)='' then raise exception '삭제할 상품을 선택해 주세요.' using errcode='22023';end if;
 -- Purchase takes FOR SHARE on this same item: a purchase either finishes first or sees the closed sale.
 select * into item from public.shop_items where id=p_item_id for update;
 if not found then raise exception '상품을 찾을 수 없습니다.' using errcode='22023';end if;
 if item.is_event then raise exception '상점 상품만 삭제할 수 있습니다. 이벤트 지급 아이템은 이 메뉴의 대상이 아닙니다.' using errcode='22023';end if;
 already:=item.archived_at is not null;
 if not already then
  update public.shop_items set active=false,archived_at=now(),archived_by=auth.uid() where id=p_item_id;
 else
  update public.shop_items set active=false where id=p_item_id and active;
 end if;
 return jsonb_build_object('status',case when already then 'already_archived' else 'archived' end,'item_id',item.id,'item_name',item.name);
end;$$;
revoke all on function public.admin_archive_shop_item_v1(text) from public,anon,authenticated;
grant execute on function public.admin_archive_shop_item_v1(text) to authenticated;
notify pgrst,'reload schema';
commit;
