-- 중복 병합 함수 수정 + 병합 기록·되돌리기 (20261201000000_carwash_pipeline.sql 다음에 적용)
-- 1) PUBLIC-KAKAO 병합에서 kakao_id 유니크(car_wash_kakao_id_key) 위반: keep 에 drop 의 kakao_id 를 넣기 전에
--    drop 의 kakao_id 를 비운다.
-- 2) 빈 칸만 채움: keep 값이 null/''(bay_count 0, has_* false, images 비어 있음)일 때만 drop 값.
--    상호·주소·좌표·external_id·source 는 건드리지 않는다.
-- 3) 병합마다 car_wash_merge_log 에 keep/drop 원래 행과 옮긴 리뷰·즐겨찾기·제보 id 를 남기고,
--    unmerge_car_wash(drop) 로 그 병합 하나를 되돌린다.
-- 운영 적용은 오너 승인 후. 함수는 service_role 전용.

begin;

create table if not exists infowash.car_wash_merge_log (
  id bigserial primary key,
  batch text,                                   -- 예: 'dedupe-2026-12-tier1'
  -- FK 를 걸지 않는다: release 롤백이 그 release 가 넣은 행을 지울 때 기록 때문에 실패하지 않도록
  keep_id uuid not null,
  drop_id uuid not null,
  keep_before jsonb not null,                   -- 병합 직전 keep 행(location 제외)
  drop_before jsonb not null,                   -- 병합 직전 drop 행(location 제외)
  review_ids uuid[] not null default '{}',      -- drop → keep 으로 옮긴 리뷰
  favorite_ids uuid[] not null default '{}',    -- drop → keep 으로 옮긴 즐겨찾기
  deleted_favorites jsonb not null default '[]', -- 같은 사용자가 keep 도 즐겨찾기해서 지운 drop 쪽 행
  report_ids uuid[] not null default '{}',      -- drop → keep 으로 옮긴 제보
  merged_at timestamptz not null default now(),
  unmerged_at timestamptz
);
create index if not exists car_wash_merge_log_drop_idx on infowash.car_wash_merge_log (drop_id);
create index if not exists car_wash_merge_log_batch_idx on infowash.car_wash_merge_log (batch);
alter table infowash.car_wash_merge_log enable row level security;  -- 정책 없음: service_role 만

drop function if exists infowash.merge_car_wash(uuid, uuid);

-- 결과: {"merged": true, "log_id", "reviews", "favorites", "favorites_deleted", "reports"}
--       또는 {"merged": false, "reason": ...} (상태가 맞지 않으면 아무것도 바꾸지 않음)
create or replace function infowash.merge_car_wash(p_keep uuid, p_drop uuid, p_batch text default null)
returns jsonb language plpgsql set search_path = infowash, public as $$
declare
  k infowash.car_wash;
  d infowash.car_wash;
  v_log bigint;
  v_rev uuid[];
  v_fav uuid[];
  v_fav_del jsonb;
  v_rep uuid[];
begin
  if p_keep = p_drop then raise exception 'keep = drop'; end if;
  -- 두 행을 id 순서로 잠가 교착을 피한다
  perform 1 from infowash.car_wash where id in (p_keep, p_drop) order by id for update;
  select * into k from infowash.car_wash where id = p_keep;
  select * into d from infowash.car_wash where id = p_drop;
  if k.id is null or d.id is null then
    raise exception 'car_wash % 또는 % 없음', p_keep, p_drop;
  end if;
  if d.status = 'MERGED' and d.merged_into = p_keep then
    return jsonb_build_object('merged', false, 'reason', 'already merged');
  end if;
  if d.status <> 'ACTIVE' then
    return jsonb_build_object('merged', false, 'reason', 'drop status ' || d.status);
  end if;
  if k.status <> 'ACTIVE' then
    return jsonb_build_object('merged', false, 'reason', 'keep status ' || k.status);
  end if;
  if exists (select 1 from infowash.car_wash where merged_into = p_drop) then
    return jsonb_build_object('merged', false, 'reason', 'drop 에 이미 병합된 행이 있음(연쇄 병합 금지)');
  end if;

  with m as (update infowash.review set car_wash_id = p_keep where car_wash_id = p_drop returning id)
  select coalesce(array_agg(id), '{}') into v_rev from m;
  with m as (
    delete from infowash.favorite f where f.car_wash_id = p_drop
      and exists (select 1 from infowash.favorite g where g.car_wash_id = p_keep and g.user_id = f.user_id)
    returning to_jsonb(f) j)
  select coalesce(jsonb_agg(j), '[]') into v_fav_del from m;
  with m as (update infowash.favorite set car_wash_id = p_keep where car_wash_id = p_drop returning id)
  select coalesce(array_agg(id), '{}') into v_fav from m;
  with m as (update infowash.report set car_wash_id = p_keep where car_wash_id = p_drop returning id)
  select coalesce(array_agg(id), '{}') into v_rep from m;

  -- kakao_id 는 유니크: keep 이 비어 있어 drop 값을 옮길 때는 drop 쪽을 먼저 비운다
  if nullif(k.kakao_id, '') is null and nullif(d.kakao_id, '') is not null then
    update infowash.car_wash set kakao_id = null where id = p_drop;
  end if;

  update infowash.car_wash c set
    phone        = coalesce(nullif(k.phone, ''), d.phone),
    open_hours   = coalesce(nullif(k.open_hours, ''), d.open_hours),
    road_address = coalesce(nullif(k.road_address, ''), d.road_address),
    kakao_id     = coalesce(nullif(k.kakao_id, ''), d.kakao_id),
    place_url    = coalesce(nullif(k.place_url, ''), d.place_url),
    price_info   = coalesce(nullif(k.price_info, ''), d.price_info),
    bay_count    = case when coalesce(k.bay_count, 0) = 0 then d.bay_count else k.bay_count end,
    has_vacuum   = coalesce(k.has_vacuum, false) or coalesce(d.has_vacuum, false),
    has_air_gun  = coalesce(k.has_air_gun, false) or coalesce(d.has_air_gun, false),
    has_mat_wash = coalesce(k.has_mat_wash, false) or coalesce(d.has_mat_wash, false),
    has_toilet   = coalesce(k.has_toilet, false) or coalesce(d.has_toilet, false),
    has_waiting  = coalesce(k.has_waiting, false) or coalesce(d.has_waiting, false),
    images       = case when coalesce(array_length(k.images, 1), 0) = 0 then d.images else k.images end,
    updated_at   = now()
  where c.id = p_keep;

  update infowash.car_wash set status = 'MERGED', merged_into = p_keep, closed_at = now(), updated_at = now()
  where id = p_drop;

  insert into infowash.car_wash_merge_log
    (batch, keep_id, drop_id, keep_before, drop_before, review_ids, favorite_ids, deleted_favorites, report_ids)
  values (p_batch, p_keep, p_drop, to_jsonb(k) - 'location', to_jsonb(d) - 'location', v_rev, v_fav, v_fav_del, v_rep)
  returning id into v_log;

  return jsonb_build_object('merged', true, 'log_id', v_log, 'reviews', cardinality(v_rev),
                            'favorites', cardinality(v_fav), 'favorites_deleted', jsonb_array_length(v_fav_del),
                            'reports', cardinality(v_rep));
end $$;

-- 병합 하나 되돌리기(drop 기준 가장 최근 병합). 옮긴 리뷰·즐겨찾기·제보를 drop 으로 돌려놓고,
-- keep 의 칸은 '병합이 채운 값이 그대로 남아 있을 때만' 병합 전 값으로 되돌린다(그 뒤 바뀐 값은 보존).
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
  update infowash.car_wash set status = db.status, merged_into = db.merged_into, closed_at = db.closed_at,
    kakao_id = coalesce(kakao_id, db.kakao_id), updated_at = now()
  where id = p_drop;

  update infowash.car_wash_merge_log set unmerged_at = now() where id = l.id;
  return jsonb_build_object('unmerged', true, 'log_id', l.id, 'keep_id', l.keep_id, 'drop_id', p_drop,
                            'reviews', v_rev, 'favorites', v_fav, 'favorites_restored', v_fav_back, 'reports', v_rep);
end $$;

revoke all on function infowash.merge_car_wash(uuid, uuid, text) from public, anon, authenticated;
revoke all on function infowash.unmerge_car_wash(uuid) from public, anon, authenticated;
grant execute on function infowash.merge_car_wash(uuid, uuid, text) to service_role;
grant execute on function infowash.unmerge_car_wash(uuid) to service_role;
grant all on infowash.car_wash_merge_log to service_role;
grant usage, select on sequence infowash.car_wash_merge_log_id_seq to service_role;

commit;
