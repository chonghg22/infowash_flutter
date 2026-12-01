-- 세차장 데이터 월간 업데이트 파이프라인(pipeline/carwash) 준비 — 선행 작업 ③·④ + 반영/롤백/병합 함수
-- 운영 DB 적용은 오너 승인 후. 적용 전에 supabase/checks/carwash_pipeline_precheck.sql 결과를 확인할 것.
-- 적용 순서: 이 파일 → ① backfill.sql → ② dedupe.sql → (diff PR 재생성) → 승인 → apply 워크플로

begin;

-- ── 컬럼 ───────────────────────────────────────────────────────────
alter table infowash.car_wash
  add column if not exists external_id text,
  add column if not exists car_wash_type text,
  -- 파이프라인이 덮어쓰지 않을 필드 이름(앱 제보·오너 수정 반영 시 추가). 예: '{name,open_hours}'
  add column if not exists locked_fields text[] not null default '{}',
  -- 원본에서 연속으로 사라진 달 수(1 = 확인 필요, 2 이상 연속이면 폐업 처리)
  add column if not exists source_missing_months integer not null default 0,
  add column if not exists source_last_seen date,
  add column if not exists source_release_id text,      -- 이 행을 insert 한 release
  add column if not exists closed_at timestamptz,
  add column if not exists merged_into uuid references infowash.car_wash(id);

-- ── ④ status 값: CLOSED(폐업) / EXCLUDED(셀프세차장 아님) / MERGED(중복 병합) 허용 ──
do $$
declare r record;
begin
  for r in
    select conname from pg_constraint
    where conrelid = 'infowash.car_wash'::regclass and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table infowash.car_wash drop constraint %I', r.conname);
  end loop;
end $$;
alter table infowash.car_wash
  add constraint car_wash_status_check
  check (status in ('ACTIVE', 'CLOSED', 'EXCLUDED', 'MERGED', 'PENDING', 'HIDDEN'));

-- ── ③ external_id 유니크(부분 인덱스는 ON CONFLICT(external_id) 대상이 될 수 없어 전체 인덱스로 교체) ──
-- NULL 은 여러 개 허용(NULLS DISTINCT 기본값). 중복 값이 있으면 여기서 실패하므로 precheck 로 먼저 확인.
drop index if exists infowash.car_wash_external_id_idx;
create unique index if not exists car_wash_external_id_key on infowash.car_wash (external_id);

-- ── 반영 이력·스냅숏 ───────────────────────────────────────────────
create table if not exists infowash.data_release (
  id text primary key,                 -- 예: '2026-12'
  status text not null default 'APPLYING' check (status in ('APPLYING', 'APPLIED', 'ROLLED_BACK')),
  source text,
  collected_at timestamptz,
  counts jsonb,
  result jsonb,
  plan jsonb,
  created_at timestamptz not null default now(),
  applied_at timestamptz,
  rolled_back_at timestamptz
);
alter table infowash.data_release enable row level security;
drop policy if exists data_release_public_read on infowash.data_release;
-- 앱에서 '정보 기준일' 표시용으로 반영된 release 만 공개(plan 은 select 목록에서 빼서 쓸 것)
create policy data_release_public_read on infowash.data_release for select using (status = 'APPLIED');

create table if not exists infowash.car_wash_snapshot (
  release_id text not null references infowash.data_release(id) on delete cascade,
  car_wash_id uuid not null,
  row jsonb not null,
  primary key (release_id, car_wash_id)
);
alter table infowash.car_wash_snapshot enable row level security;  -- 정책 없음: service_role 만

-- 위치(geography) 재계산. location 이 생성 컬럼이면 건드리지 않는다.
create or replace function infowash._car_wash_sync_location(p_ids uuid[])
returns void language plpgsql set search_path = infowash, public, extensions as $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'infowash' and table_name = 'car_wash'
               and column_name = 'location' and is_generated = 'NEVER') then
    update infowash.car_wash
       set location = format('SRID=4326;POINT(%s %s)', lng, lat)::public.geography
     where id = any(p_ids) and lat is not null and lng is not null;
  end if;
end $$;

-- ── [6] 반영: plan 을 한 트랜잭션으로 적용 ─────────────────────────
create or replace function infowash.apply_car_wash_release(p_plan jsonb)
returns jsonb language plpgsql set search_path = infowash, public, extensions as $$
declare
  v_id text := p_plan #>> '{release,id}';
  a jsonb;
  f jsonb;
  v_n int;
  v_touched uuid[] := '{}';
  v_new uuid;
  n jsonb := jsonb_build_object('insert', 0, 'update', 0, 'close', 0, 'exclude', 0, 'missing', 0, 'reopen', 0,
                                'seen', 0, 'skipped', 0);
begin
  if v_id is null or length(v_id) > 40 then
    raise exception 'release.id 없음/형식 오류';
  end if;
  if exists (select 1 from infowash.data_release where id = v_id and status <> 'APPLYING') then
    raise exception 'release % 는 이미 처리됨(status=%)', v_id,
      (select status from infowash.data_release where id = v_id);
  end if;

  insert into infowash.data_release (id, status, source, collected_at, counts, plan)
  values (v_id, 'APPLYING', p_plan #>> '{release,source}',
          nullif(p_plan #>> '{release,collected_at}', '')::timestamptz, p_plan -> 'counts', p_plan)
  on conflict (id) do update set status = 'APPLYING', counts = excluded.counts, plan = excluded.plan;

  -- [7] 반영 직전 스냅숏(전체 행, location 제외)
  delete from infowash.car_wash_snapshot where release_id = v_id;
  insert into infowash.car_wash_snapshot (release_id, car_wash_id, row)
  select v_id, c.id, to_jsonb(c) - 'location' from infowash.car_wash c;

  for a in select value from jsonb_array_elements(coalesce(p_plan -> 'actions', '[]'::jsonb)) loop
    f := coalesce(a -> 'fields', '{}'::jsonb);
    if a ->> 'op' = 'insert' then
      insert into infowash.car_wash (name, road_address, address, lat, lng, phone, open_hours, car_wash_type,
                                     external_id, source, status, source_last_seen, source_release_id)
      values (f ->> 'name', f ->> 'road_address', coalesce(f ->> 'address', ''), (f ->> 'lat')::float8,
              (f ->> 'lng')::float8, f ->> 'phone', f ->> 'open_hours', f ->> 'car_wash_type',
              f ->> 'external_id', 'PUBLIC', 'ACTIVE', current_date, v_id)
      on conflict (external_id) do nothing
      returning id into v_new;
      if v_new is null then
        n := jsonb_set(n, '{skipped}', to_jsonb((n ->> 'skipped')::int + 1));
      else
        v_touched := v_touched || v_new;
        n := jsonb_set(n, '{insert}', to_jsonb((n ->> 'insert')::int + 1));
      end if;
      v_new := null;

    elsif a ->> 'op' in ('update', 'reopen') then
      update infowash.car_wash c set
        name          = case when f ? 'name'          and not ('name' = any(c.locked_fields))          then f ->> 'name'          else c.name end,
        road_address  = case when f ? 'road_address'  and not ('road_address' = any(c.locked_fields))  then f ->> 'road_address'  else c.road_address end,
        address       = case when f ? 'address'       and not ('address' = any(c.locked_fields))       then coalesce(f ->> 'address', c.address) else c.address end,
        phone         = case when f ? 'phone'         and not ('phone' = any(c.locked_fields))         then f ->> 'phone'         else c.phone end,
        open_hours    = case when f ? 'open_hours'    and not ('open_hours' = any(c.locked_fields))    then f ->> 'open_hours'    else c.open_hours end,
        car_wash_type = case when f ? 'car_wash_type' and not ('car_wash_type' = any(c.locked_fields)) then f ->> 'car_wash_type' else c.car_wash_type end,
        lat           = case when f ? 'lat' and not ('lat' = any(c.locked_fields)) then (f ->> 'lat')::float8 else c.lat end,
        lng           = case when f ? 'lng' and not ('lng' = any(c.locked_fields)) then (f ->> 'lng')::float8 else c.lng end,
        external_id   = case when f ? 'external_id' then f ->> 'external_id' else c.external_id end,
        status        = case when f ? 'status' then f ->> 'status' else c.status end,
        closed_at     = case when f ->> 'status' = 'ACTIVE' then null else c.closed_at end,
        updated_at    = now()
      where c.id = (a ->> 'car_wash_id')::uuid;
      get diagnostics v_n = row_count;
      v_touched := v_touched || (a ->> 'car_wash_id')::uuid;
      n := jsonb_set(n, array[a ->> 'op'], to_jsonb((n ->> (a ->> 'op'))::int + v_n));
      n := jsonb_set(n, '{skipped}', to_jsonb((n ->> 'skipped')::int + 1 - v_n));

    elsif a ->> 'op' in ('close', 'exclude') then
      update infowash.car_wash c set
        status = case when a ->> 'op' = 'close' then 'CLOSED' else 'EXCLUDED' end,
        external_id = case when f ? 'external_id' then f ->> 'external_id' else c.external_id end,
        closed_at = now(), updated_at = now()
      where c.id = (a ->> 'car_wash_id')::uuid and c.status = 'ACTIVE';
      get diagnostics v_n = row_count;
      n := jsonb_set(n, array[a ->> 'op'], to_jsonb((n ->> (a ->> 'op'))::int + v_n));
      n := jsonb_set(n, '{skipped}', to_jsonb((n ->> 'skipped')::int + 1 - v_n));

    elsif a ->> 'op' = 'missing' then
      update infowash.car_wash set source_missing_months = source_missing_months + 1
      where id = (a ->> 'car_wash_id')::uuid and status = 'ACTIVE';
      get diagnostics v_n = row_count;
      n := jsonb_set(n, '{missing}', to_jsonb((n ->> 'missing')::int + v_n));

    else
      raise exception 'seq %: 알 수 없는 op %', a ->> 'seq', a ->> 'op';
    end if;
  end loop;

  update infowash.car_wash set source_missing_months = 0, source_last_seen = current_date
  where id = any(array(select jsonb_array_elements_text(coalesce(p_plan -> 'seen_car_wash_ids', '[]'::jsonb)))::uuid[]);
  get diagnostics v_n = row_count;
  n := jsonb_set(n, '{seen}', to_jsonb(v_n));

  perform infowash._car_wash_sync_location(v_touched);

  update infowash.data_release set status = 'APPLIED', applied_at = now(), result = n where id = v_id;
  return jsonb_build_object('release', v_id, 'result', n);
end $$;

-- ── [7] 롤백: 가장 최근에 반영한 release 만 되돌린다 ───────────────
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

-- ── ② 중복 병합: drop 의 리뷰·즐겨찾기·제보를 keep 으로 옮기고 drop 은 MERGED ──
create or replace function infowash.merge_car_wash(p_keep uuid, p_drop uuid)
returns void language plpgsql set search_path = infowash, public as $$
declare d infowash.car_wash;
begin
  if p_keep = p_drop then raise exception 'keep = drop'; end if;
  select * into d from infowash.car_wash where id = p_drop for update;
  if d.id is null or not exists (select 1 from infowash.car_wash where id = p_keep) then
    raise exception 'car_wash % 또는 % 없음', p_keep, p_drop;
  end if;
  if d.status <> 'ACTIVE' then return; end if;  -- 이미 처리됨

  update infowash.review set car_wash_id = p_keep where car_wash_id = p_drop;
  delete from infowash.favorite f where f.car_wash_id = p_drop
    and exists (select 1 from infowash.favorite g where g.car_wash_id = p_keep and g.user_id = f.user_id);
  update infowash.favorite set car_wash_id = p_keep where car_wash_id = p_drop;
  update infowash.report set car_wash_id = p_keep where car_wash_id = p_drop;

  update infowash.car_wash k set
    phone = coalesce(k.phone, d.phone), open_hours = coalesce(k.open_hours, d.open_hours),
    road_address = coalesce(k.road_address, d.road_address), kakao_id = coalesce(k.kakao_id, d.kakao_id),
    place_url = coalesce(k.place_url, d.place_url), price_info = coalesce(k.price_info, d.price_info),
    bay_count = greatest(coalesce(k.bay_count, 0), coalesce(d.bay_count, 0)),
    has_vacuum = k.has_vacuum or d.has_vacuum, has_air_gun = k.has_air_gun or d.has_air_gun,
    has_mat_wash = k.has_mat_wash or d.has_mat_wash, has_toilet = k.has_toilet or d.has_toilet,
    has_waiting = k.has_waiting or d.has_waiting,
    images = case when coalesce(array_length(k.images, 1), 0) = 0 then d.images else k.images end,
    updated_at = now()
  where k.id = p_keep;

  update infowash.car_wash set status = 'MERGED', merged_into = p_keep, closed_at = now(), updated_at = now()
  where id = p_drop;
end $$;

-- service_role 만 실행
revoke all on function infowash.apply_car_wash_release(jsonb) from public, anon, authenticated;
revoke all on function infowash.rollback_car_wash_release(text) from public, anon, authenticated;
revoke all on function infowash.merge_car_wash(uuid, uuid) from public, anon, authenticated;
revoke all on function infowash._car_wash_sync_location(uuid[]) from public, anon, authenticated;
grant execute on function infowash.apply_car_wash_release(jsonb) to service_role;
grant execute on function infowash.rollback_car_wash_release(text) to service_role;
grant execute on function infowash.merge_car_wash(uuid, uuid) to service_role;
grant execute on function infowash._car_wash_sync_location(uuid[]) to service_role;
grant select on infowash.data_release to anon, authenticated;
grant all on infowash.data_release, infowash.car_wash_snapshot to service_role;

commit;
