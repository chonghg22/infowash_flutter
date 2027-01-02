-- 앱에 보이는(ACTIVE) 행의 출처가 카카오면 DB 가 거절한다.
-- 자동으로 적용되지 않게 migrations 밖에 둔다. 카카오 행이 하나라도 보이는 동안에는 실패한다.
--
-- 적용 순서(모두 오너 승인 후)
--   1. supabase/migrations/20270103000000_carwash_keep_kakao_hidden.sql
--   2. 카카오 행 정리 SQL(저장소에 없음. 세차장 목록이 들어 있어 로컬에만 둔다)
--   3. 앱과 숫자 확인
--   4. 이 파일
-- 정리를 되돌리려면 먼저 이 제약을 뺀다:
--   alter table infowash.car_wash drop constraint if exists car_wash_no_visible_kakao;

begin;
set local lock_timeout = '5s';

do $$
declare n int;
begin
  select count(*) into n from infowash.car_wash where source = 'KAKAO' and status = 'ACTIVE';
  if n > 0 then raise exception '보이는 카카오 행이 %건 있음. 정리 SQL 을 먼저 적용할 것', n; end if;
end $$;

-- status 를 비워 두는 것도 막는다(null 은 check 를 통과한다)
alter table infowash.car_wash add constraint car_wash_no_visible_kakao
  check (source is distinct from 'KAKAO' or coalesce(status, 'ACTIVE') <> 'ACTIVE');

commit;
