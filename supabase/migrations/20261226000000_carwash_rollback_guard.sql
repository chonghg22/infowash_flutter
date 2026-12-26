-- 롤백 보호: release 를 반영한 뒤 중복 병합(merge_car_wash)이 있었으면 그 release 의 롤백을 막는다.
-- 20261201000000_carwash_pipeline.sql 의 rollback_car_wash_release 에 확인 하나만 더한 것이고 나머지는 같다.
-- 운영 적용은 오너 승인 후. 적용하지 않아도 수집·비교·반영은 그대로 동작한다.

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
    and not exists (select 1 from infowash.report p where p.car_wash_id = c.id);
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

revoke all on function infowash.rollback_car_wash_release(text) from public, anon, authenticated;
grant execute on function infowash.rollback_car_wash_release(text) to service_role;

commit;
