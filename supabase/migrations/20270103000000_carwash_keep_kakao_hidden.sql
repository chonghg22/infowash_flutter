-- 롤백과 병합 취소가 숨긴 카카오 행을 다시 보이게 하지 않도록 막는다.
-- 20261226000000_carwash_rollback_guard.sql(병합 뒤 롤백 금지)의 내용을 포함한다. 그 파일을 적용하지 않았어도 이것만 적용하면 된다.
-- 1) rollback_car_wash_release: 카카오 행은 복원하지 않고, 병합 대상인 행은 지우지 않고 숨긴다.
-- 2) unmerge_car_wash: 카카오 행은 ACTIVE 대신 HIDDEN 으로 되돌린다.
-- 데이터는 바꾸지 않는다. 운영 적용은 오너 승인 후.

begin;

create or replace function infowash.rollback_car_wash_release(p_release_id text)
returns jsonb language plpgsql set search_path = infowash, public, extensions as $$
declare
  v_deleted int := 0;
  v_closed int := 0;
  v_restored int := 0;
  v_ids uuid[];
begin
  if not exists (select 1 from infowash.data_release where id = p_release_id and status = 'APPLIED') then
    raise exception 'release % 가 APPLIED 상태가 아님', p_release_id;
  end if;
  if exists (select 1 from infowash.data_release
             where status = 'APPLIED' and applied_at > (select applied_at from infowash.data_release where id = p_release_id)) then
    raise exception '더 나중에 반영된 release 가 있음. 최신 것부터 되돌릴 것';
  end if;

  -- 스냅숏은 병합 전 상태라 그대로 복원하면 MERGED 행이 ACTIVE 로 돌아와 중복이 다시 보이고,
  -- 옮긴 리뷰·즐겨찾기·kakao_id 와 어긋난다.
  if exists (select 1 from infowash.car_wash_merge_log
             where unmerged_at is null
               and merged_at > (select applied_at from infowash.data_release where id = p_release_id)) then
    raise exception 'release % 반영 뒤에 중복 병합이 있음. unmerge_car_wash 로 병합을 먼저 되돌릴 것', p_release_id;
  end if;

  -- 이 release 가 넣은 행: 참조(리뷰·즐겨찾기·제보)가 없으면 삭제, 있으면 숨김
  delete from infowash.car_wash c
  where c.source_release_id = p_release_id
    and not exists (select 1 from infowash.car_wash_snapshot s where s.release_id = p_release_id and s.car_wash_id = c.id)
    and not exists (select 1 from infowash.review r where r.car_wash_id = c.id)
    and not exists (select 1 from infowash.favorite v where v.car_wash_id = c.id)
    and not exists (select 1 from infowash.report p where p.car_wash_id = c.id)
    and not exists (select 1 from infowash.car_wash m where m.merged_into = c.id);  -- 병합 대상이면 숨김만
  get diagnostics v_deleted = row_count;
  update infowash.car_wash c set status = 'HIDDEN', updated_at = now()
  where c.source_release_id = p_release_id
    and not exists (select 1 from infowash.car_wash_snapshot s where s.release_id = p_release_id and s.car_wash_id = c.id);
  get diagnostics v_closed = row_count;

  -- 파이프라인이 다루는 컬럼만 스냅숏 값으로 복원(그 뒤 앱에서 생긴 리뷰 등은 보존)
  with restored as (
    update infowash.car_wash c set
      name = s.row ->> 'name', road_address = s.row ->> 'road_address', address = s.row ->> 'address',
      lat = (s.row ->> 'lat')::float8, lng = (s.row ->> 'lng')::float8, phone = s.row ->> 'phone',
      open_hours = s.row ->> 'open_hours', car_wash_type = s.row ->> 'car_wash_type',
      external_id = s.row ->> 'external_id', status = s.row ->> 'status',
      closed_at = nullif(s.row ->> 'closed_at', '')::timestamptz,
      source_missing_months = coalesce((s.row ->> 'source_missing_months')::int, 0),
      source_last_seen = nullif(s.row ->> 'source_last_seen', '')::date,
      updated_at = now()
    from infowash.car_wash_snapshot s
    where s.release_id = p_release_id and s.car_wash_id = c.id
      -- 월간 반영은 카카오 행을 바꾸지 않는다. 스냅숏 값으로 되돌리면 숨긴 행이 다시 보이므로 건드리지 않는다.
      and c.source is distinct from 'KAKAO'
      and (c.name, c.road_address, c.address, c.lat, c.lng, c.phone, c.open_hours, c.car_wash_type, c.external_id,
           c.status, c.source_missing_months)
          is distinct from
          (s.row ->> 'name', s.row ->> 'road_address', s.row ->> 'address', (s.row ->> 'lat')::float8,
           (s.row ->> 'lng')::float8, s.row ->> 'phone', s.row ->> 'open_hours', s.row ->> 'car_wash_type',
           s.row ->> 'external_id', s.row ->> 'status', coalesce((s.row ->> 'source_missing_months')::int, 0))
    returning c.id
  )
  select array_agg(id) into v_ids from restored;
  v_restored := coalesce(array_length(v_ids, 1), 0);
  perform infowash._car_wash_sync_location(coalesce(v_ids, '{}'));

  update infowash.data_release set status = 'ROLLED_BACK', rolled_back_at = now() where id = p_release_id;
  return jsonb_build_object('release', p_release_id, 'deleted', v_deleted, 'hidden', v_closed, 'restored', v_restored);
end $$;

create or replace function infowash.unmerge_car_wash(p_drop uuid)
returns jsonb language plpgsql set search_path = infowash, public as $$
declare
  l infowash.car_wash_merge_log;
  kb infowash.car_wash;
  db infowash.car_wash;
  v_rev int; v_fav int; v_fav_back int; v_rep int;
begin
  select * into l from infowash.car_wash_merge_log
  where drop_id = p_drop and unmerged_at is null order by id desc limit 1 for update;
  if l.id is null then raise exception '되돌릴 병합 없음: %', p_drop; end if;
  if exists (select 1 from infowash.car_wash_merge_log
             where unmerged_at is null and id > l.id and (drop_id = l.keep_id or keep_id = p_drop)) then
    raise exception '이 병합 뒤에 관련 병합이 있음. 나중 것부터 되돌릴 것';
  end if;
  perform 1 from infowash.car_wash where id in (l.keep_id, l.drop_id) order by id for update;
  if not exists (select 1 from infowash.car_wash where id = p_drop and status = 'MERGED' and merged_into = l.keep_id) then
    raise exception 'drop % 가 더 이상 MERGED(→%) 상태가 아님', p_drop, l.keep_id;
  end if;
  kb := jsonb_populate_record(null::infowash.car_wash, l.keep_before);
  db := jsonb_populate_record(null::infowash.car_wash, l.drop_before);

  update infowash.review set car_wash_id = p_drop where id = any(l.review_ids) and car_wash_id = l.keep_id;
  get diagnostics v_rev = row_count;
  update infowash.favorite f set car_wash_id = p_drop where f.id = any(l.favorite_ids) and f.car_wash_id = l.keep_id
    and not exists (select 1 from infowash.favorite g where g.car_wash_id = p_drop and g.user_id = f.user_id);
  get diagnostics v_fav = row_count;
  insert into infowash.favorite
  select * from jsonb_populate_recordset(null::infowash.favorite, l.deleted_favorites)
  on conflict do nothing;
  get diagnostics v_fav_back = row_count;
  update infowash.report set car_wash_id = p_drop where id = any(l.report_ids) and car_wash_id = l.keep_id;
  get diagnostics v_rep = row_count;

  -- keep: 병합이 drop 값으로 채운 칸만 되돌림(현재 값 = drop 원래 값 이고 병합 전 값과 다를 때)
  update infowash.car_wash c set
    phone        = case when c.phone is not distinct from db.phone and c.phone is distinct from kb.phone then kb.phone else c.phone end,
    open_hours   = case when c.open_hours is not distinct from db.open_hours and c.open_hours is distinct from kb.open_hours then kb.open_hours else c.open_hours end,
    road_address = case when c.road_address is not distinct from db.road_address and c.road_address is distinct from kb.road_address then kb.road_address else c.road_address end,
    kakao_id     = case when c.kakao_id is not distinct from db.kakao_id and c.kakao_id is distinct from kb.kakao_id then kb.kakao_id else c.kakao_id end,
    place_url    = case when c.place_url is not distinct from db.place_url and c.place_url is distinct from kb.place_url then kb.place_url else c.place_url end,
    price_info   = case when c.price_info is not distinct from db.price_info and c.price_info is distinct from kb.price_info then kb.price_info else c.price_info end,
    bay_count    = case when c.bay_count is not distinct from db.bay_count and c.bay_count is distinct from kb.bay_count then kb.bay_count else c.bay_count end,
    has_vacuum   = case when c.has_vacuum and not coalesce(kb.has_vacuum, false) and coalesce(db.has_vacuum, false) then kb.has_vacuum else c.has_vacuum end,
    has_air_gun  = case when c.has_air_gun and not coalesce(kb.has_air_gun, false) and coalesce(db.has_air_gun, false) then kb.has_air_gun else c.has_air_gun end,
    has_mat_wash = case when c.has_mat_wash and not coalesce(kb.has_mat_wash, false) and coalesce(db.has_mat_wash, false) then kb.has_mat_wash else c.has_mat_wash end,
    has_toilet   = case when c.has_toilet and not coalesce(kb.has_toilet, false) and coalesce(db.has_toilet, false) then kb.has_toilet else c.has_toilet end,
    has_waiting  = case when c.has_waiting and not coalesce(kb.has_waiting, false) and coalesce(db.has_waiting, false) then kb.has_waiting else c.has_waiting end,
    images       = case when c.images is not distinct from db.images and c.images is distinct from kb.images then kb.images else c.images end,
    updated_at   = now()
  where c.id = l.keep_id;

  -- drop: 병합 전 상태로(kakao_id 는 keep 쪽을 먼저 되돌린 뒤라 유니크 위반 없음)
  -- 카카오에서 온 행은 병합을 되돌려도 다시 보이게 하지 않는다
  update infowash.car_wash set
    status = case when source = 'KAKAO' and db.status = 'ACTIVE' then 'HIDDEN' else db.status end, merged_into = db.merged_into, closed_at = db.closed_at,
    kakao_id = coalesce(kakao_id, db.kakao_id), updated_at = now()
  where id = p_drop;

  update infowash.car_wash_merge_log set unmerged_at = now() where id = l.id;
  return jsonb_build_object('unmerged', true, 'log_id', l.id, 'keep_id', l.keep_id, 'drop_id', p_drop,
                            'reviews', v_rev, 'favorites', v_fav, 'favorites_restored', v_fav_back, 'reports', v_rep);
end $$;

revoke all on function infowash.rollback_car_wash_release(text) from public, anon, authenticated;
revoke all on function infowash.unmerge_car_wash(uuid) from public, anon, authenticated;
grant execute on function infowash.rollback_car_wash_release(text) to service_role;
grant execute on function infowash.unmerge_car_wash(uuid) to service_role;

commit;
