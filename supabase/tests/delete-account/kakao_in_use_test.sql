-- 다른 앱이 따로 적어 둔 카카오 회원번호를 확인하는 SQL 시험. 빈 임시 Postgres에서만 돌린다(sql_test.sh).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

-- ── Supabase 흉내 ───────────────────────────────────────────────────────────
create role anon; create role authenticated; create role service_role bypassrls;
create role sb_postgres bypassrls;      -- SQL Editor의 postgres(슈퍼유저가 아님)
create schema auth; create schema infowash authorization sb_postgres;
grant usage on schema auth to sb_postgres;
grant usage on schema infowash to anon, authenticated, service_role;
create table auth.users (id uuid primary key);
alter table auth.users enable row level security;
grant select, insert, update, delete, references on auth.users to sb_postgres;
\ir sql_helpers.sql
\set info '11111111-1111-4111-8111-111111111111'
\set vault '22222222-2222-4222-8222-222222222222'
\set twice '33333333-3333-4333-8333-333333333333'
insert into auth.users select unnest(array[:'info', :'vault', :'twice']::uuid[]);
set check_function_bodies = off;
create function t.in_use(n text) returns text language sql as $$ select infowash.delete_account_kakao_in_use(n)::text $$;
create function t.finish(u text) returns text language sql as $$ select infowash.delete_account_finish(u::uuid) $$;
\set OLD '/repo/migrations/20261227100000_delete_account_keep_shared_login.sql'
\set F '/repo/migrations/20270102000000_delete_account_kakao_in_use.sql'
\set psql 'psql -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -qAt -U postgres -d t_kakao'
\setenv PSQL :psql
\setenv F :F

-- ── 1. 적용 ─────────────────────────────────────────────────────────────────
set role sb_postgres;
\i :OLD
reset role;
select pg_get_functiondef('infowash.delete_account_finish'::regproc) as old_finish \gset
-- sharevault 표를 읽지 못하면 전체가 취소되고 앞 판이 그대로다.
\! PGOPTIONS='-c role=sb_postgres' $PSQL -f $F > /tmp/notable.txt 2>&1
\set out `cat /tmp/notable.txt`
select t.is('표 없음: 적용 취소', (:'out' like '%3F000%' or :'out' like '%42P01%')::text, 'true');
select t.is('표 없음: 새 함수가 남지 않음', to_regproc('infowash.delete_account_kakao_in_use')::text, null);
select t.is('표 없음: 앞 판 그대로', pg_get_functiondef('infowash.delete_account_finish'::regproc), :'old_finish');
grant create on database t_kakao to sb_postgres;
set role sb_postgres;
create schema sharevault;
create table sharevault.profiles (id uuid primary key references auth.users on delete cascade, kakao_id bigint unique, nickname text);
alter table sharevault.profiles enable row level security;
insert into sharevault.profiles values (:'vault', 9007199254740993, '시험');
\i :F
\i :F
reset role;
select pg_get_functiondef('infowash.delete_account_finish'::regproc) as new_finish \gset
select t.is('마지막 단계에서 바뀐 것은 답 하나',
  regexp_replace(replace(:'new_finish', '''gone''', '''deleted'''), ' +', ' ', 'g'), regexp_replace(:'old_finish', ' +', ' ', 'g'));
select t.is('적용해도 계정은 그대로', count(*)::text, '3') from auth.users;

-- ── 2. 확인 ─────────────────────────────────────────────────────────────────
set role service_role;
select t.denied('service_role은 그 표를 직접 읽지 못함', 'select * from sharevault.profiles', '42501');
select t.is('로그인 계정으로는 같은 사람인지 모름', infowash.delete_account_used_elsewhere(:'info')::text, 'false');
select t.is('적어 둔 번호', t.in_use('9007199254740993'), 'true');
select t.is('double로 바꾸면 같아지는 번호', t.in_use('9007199254740992'), 'false');
select t.is('앞뒤가 겹치는 번호', t.in_use('90071992547409930') || t.in_use('900719925474099'), 'falsefalse');
select t.is('숫자가 아니거나 너무 커도 오류가 아님', t.in_use('x') || t.in_use('') || t.in_use(repeat('9', 40)), 'falsefalsefalse');
select t.denied('번호가 null', 'select t.in_use(null)', 'P0001');
reset role;
-- 열이 글자여도 같다.
begin;
alter table sharevault.profiles alter kakao_id type text;
set local role service_role;
select t.is('글자 열', t.in_use('9007199254740993') || t.in_use('1'), 'truefalse');
rollback;

-- ── 3. 권한과 확인 실패 ─────────────────────────────────────────────────────
select t.denied(r || ' ' || q, format('set local role %I; select infowash.%s', r, q), '42501')
from unnest(array['anon', 'authenticated']) r,
  unnest(array['delete_account_kakao_in_use(''1'')', 'delete_account_finish(gen_random_uuid())']) q;
select t.is('새로 만든 환경에서도 service_role만', string_agg(distinct g.grantee::regrole::text, ',' order by g.grantee::regrole::text), 'sb_postgres,service_role')
from pg_proc p, aclexplode(p.proacl) g where p.proname in ('delete_account_kakao_in_use', 'delete_account_finish') and g.grantee <> 0;
select t.is('모두에게 연 권한 없음', count(*)::text, '0')
from pg_proc p, aclexplode(p.proacl) g where p.proname like 'delete_account_%' and g.grantee = 0;
create function t.stops(what text, state text) returns void language plpgsql as $$ begin
  set local role service_role;
  perform t.denied('[확인 실패] ' || what, 'select t.in_use(''9007199254740993'')', state);
  reset role;
end $$;
begin; alter role sb_postgres nobypassrls; alter table sharevault.profiles force row level security; select t.stops('접근 규칙에 가림', '42501'); rollback;
begin; alter table sharevault.profiles rename kakao_id to kakao_no; select t.stops('열 이름이 바뀜', '42703'); rollback;
begin; alter table sharevault.profiles rename to members; select t.stops('표 이름이 바뀜', '42P01'); rollback;
\! ($PSQL -c "begin; lock table sharevault.profiles in access exclusive mode; select pg_sleep(5)" > /dev/null 2>&1 &); sleep 1
select t.stops('잠긴 표', '55P03');
select pg_sleep(2) \g /dev/null

-- ── 4. 마지막 단계의 답 ─────────────────────────────────────────────────────
set role service_role;
select t.is('다른 앱이 쓰는 계정은 남김', t.finish(:'vault'), 'kept');
select t.is('지움', t.finish(:'info'), 'deleted');
select t.is('이미 없음', t.finish(:'info'), 'gone');
reset role;
-- 두 기기에서 동시에: 한쪽만 'deleted'를 받는다.
\! ($PSQL -c "begin; set local role service_role; select infowash.delete_account_finish('33333333-3333-4333-8333-333333333333'); select pg_sleep(2); commit" > /tmp/first.txt 2>&1 &); sleep 1
set role service_role;
select t.is('[동시] 나중 요청', t.finish(:'twice'), 'gone');
reset role;
select pg_sleep(0.5) \g /dev/null
\set out `tr -d '\n' < /tmp/first.txt`
select t.is('[동시] 먼저 온 요청', :'out', 'deleted');

-- ── 5. 되돌리기 ─────────────────────────────────────────────────────────────
\! grep -E '^--   drop function' $F | sed 's/^-- *//' > /tmp/revert.sql
set role sb_postgres;
\i /tmp/revert.sql
\i :OLD
reset role;
select t.is('되돌린 뒤 새 함수 없음', to_regproc('infowash.delete_account_kakao_in_use')::text, null);
select t.is('되돌린 뒤 앞 판과 같음', pg_get_functiondef('infowash.delete_account_finish'::regproc), :'old_finish');
\echo ALL OK kakao
