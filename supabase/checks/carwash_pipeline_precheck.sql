-- 20261201000000_carwash_pipeline.sql 적용 전/후 점검(읽기 전용). Supabase SQL Editor 에서 실행.

-- 1) status 값 분포와 기존 CHECK 제약(마이그레이션이 status 관련 CHECK 를 교체함)
select status, source, count(*) from infowash.car_wash group by 1, 2 order by 1, 2;
select conname, pg_get_constraintdef(oid) from pg_constraint
where conrelid = 'infowash.car_wash'::regclass and contype = 'c';

-- 2) external_id 중복(있으면 유니크 인덱스 생성 실패) / 기존 인덱스
select external_id, count(*) from infowash.car_wash where external_id is not null group by 1 having count(*) > 1;
select indexname, indexdef from pg_indexes where schemaname = 'infowash' and tablename = 'car_wash';

-- 3) ④ 지도 RPC 가 ACTIVE 만 돌려주는지(정의에 status = 'ACTIVE' 조건이 있어야 함)
select pg_get_functiondef(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'infowash' and p.proname = 'get_nearby_car_washes';

-- 4) location 이 생성 컬럼인지 / car_wash 트리거(위치 자동 계산 여부)
select column_name, is_generated, generation_expression from information_schema.columns
where table_schema = 'infowash' and table_name = 'car_wash' and column_name = 'location';
select tgname, pg_get_triggerdef(oid) from pg_trigger
where tgrelid = 'infowash.car_wash'::regclass and not tgisinternal;

-- 5) favorite 의 (user_id, car_wash_id) 유니크 여부(병합 함수가 충돌 행을 먼저 지움)
select indexname, indexdef from pg_indexes where schemaname = 'infowash' and tablename = 'favorite';
