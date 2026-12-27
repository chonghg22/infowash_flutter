-- 다른 앱도 쓰는 사람의 로그인 계정을 남기는 SQL 시험. 빈 임시 Postgres에서만 돌린다(sql_test.sh).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

-- ── Supabase 흉내: auth.users의 주인은 따로 있고 RLS가 켜져 있다 ────────────────
create role anon; create role authenticated; create role service_role bypassrls;
create role sb_postgres bypassrls;      -- SQL Editor의 postgres(슈퍼유저가 아님)
create schema auth; create schema infowash authorization sb_postgres;
grant usage on schema auth to sb_postgres;
grant usage on schema infowash to anon, authenticated, service_role;
create table auth.users (id uuid primary key, phone text unique);
create table auth.identities (user_id uuid references auth.users on delete cascade);
create table auth.sessions (user_id uuid references auth.users on delete cascade);
alter table auth.users enable row level security;
grant select, references on auth.users to sb_postgres;
set role sb_postgres;
create table infowash.review (user_id uuid references auth.users);
create table infowash.user_profile (id uuid primary key references auth.users, nickname text);
grant all on all tables in schema infowash to service_role;
reset role;

\ir sql_helpers.sql
\set info '11111111-1111-4111-8111-111111111111'
\set both '22222222-2222-4222-8222-222222222222'
\set other '33333333-3333-4333-8333-333333333333'
\set none '44444444-4444-4444-8444-444444444444'
\set late '55555555-5555-4555-8555-555555555555'
insert into auth.users select unnest(array[:'info', :'both', :'other', :'none', :'late']::uuid[]);
insert into auth.identities select id from auth.users;
insert into auth.sessions select id from auth.users;
insert into infowash.user_profile select id, 'n' from auth.users where id in (:'info', :'both', :'late');
set check_function_bodies = off;   -- 아래 두 함수는 적용 전에 만든다
create function t.has(u text) returns text language sql security definer as
  $$ select (exists (select 1 from auth.users where id = u::uuid))::text $$;
create function t.used(u text) returns text language sql as $$ select infowash.delete_account_used_elsewhere(u::uuid)::text $$;
create function t.finish(u text) returns text language sql as $$ select infowash.delete_account_finish(u::uuid) $$;
\set F '/repo/migrations/20261227100000_delete_account_keep_shared_login.sql'
\set psql 'psql -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -qAt -U postgres -d t_shared'
\setenv PSQL :psql

-- ── 1. 적용 ─────────────────────────────────────────────────────────────────
-- 만드는 역할이 계정을 지울 권한이 없으면 전체가 취소된다.
\setenv F :F
\! PGOPTIONS='-c role=sb_postgres' $PSQL -f $F > /tmp/noperm.txt 2>&1
\set out `cat /tmp/noperm.txt`
select t.is('권한 없음: 적용 취소', (:'out' like '%42501%')::text, 'true');
select t.is('권한 없음: 함수가 남지 않음', to_regproc('infowash.delete_account_finish')::text, null);
grant select, insert, update, delete on auth.users to sb_postgres;
set role sb_postgres;
\i :F
\i :F
reset role;
select t.is('적용해도 사라진 계정 없음', count(*)::text, '5') from auth.users;

-- ── 2. 다른 앱 표가 없는 환경 ───────────────────────────────────────────────
set role service_role;
select t.is('[표 없음] 쓰는 앱 없음', t.used(:'info'), 'false');
begin;
delete from infowash.user_profile where id = :'info';
select t.is('[표 없음] 계정 삭제', t.finish(:'info'), 'deleted');
select t.is('[표 없음] 계정이 없어짐', t.has(:'info'), 'false');
rollback;

-- ── 3. 다른 앱 표가 있는 환경 ─────────────────────────────────
reset role;
grant create on database t_shared to sb_postgres;
set role sb_postgres;
create schema app_a; create schema app_b;
create table app_a.members (id bigint generated always as identity, auth_id uuid,
  constraint members_auth_id_fkey foreign key (auth_id) references auth.users(id) on delete cascade);
create table app_b.people (id uuid primary key references auth.users(id) on delete cascade, memo text);
alter table app_a.members enable row level security;
alter table app_b.people enable row level security;
insert into app_a.members (auth_id) values (:'both');
insert into app_b.people values (:'other');
reset role;
set role service_role;
select t.denied('service_role은 다른 앱 표를 직접 읽지 못함', 'select * from app_a.members', '42501');
select t.is('[둘 다] 쓰는 앱 있음', t.used(:'both'), 'true');
select t.is('[다른 앱만] 쓰는 앱 있음', t.used(:'other'), 'true');
select t.is('[인포워시만] 쓰는 앱 없음', t.used(:'info'), 'false');
select t.is('[없음] 쓰는 앱 없음', t.used(:'none'), 'false');
select t.denied('인포워시 자료가 남아 있으면 지우지 않고 오류', format('select t.finish(%L)', :'info'), '23503');
delete from infowash.user_profile where id in (:'info', :'both');
select t.is('[둘 다] 남김', t.finish(:'both'), 'kept');
select t.is('[둘 다] 다시 불러도 남김', t.finish(:'both'), 'kept');
select t.is('[다른 앱만] 남김', t.finish(:'other'), 'kept');
select t.is('[인포워시만] 지움', t.finish(:'info'), 'deleted');
select t.is('[인포워시만] 두 번째 호출도 성공', t.finish(:'info'), 'deleted');
select t.is('[없음] 지움', t.finish(:'none'), 'deleted');
reset role;
select t.is('남은 계정', string_agg(left(id::text, 1), ',' order by id), '2,3,5') from auth.users;
select t.is('로그인 수단은 계정과 함께 남거나 지워짐',
  (select count(*) from auth.identities) || ',' || (select count(*) from auth.sessions), '3,3');
select t.is('다른 앱 자료 그대로', (select count(*) from app_a.members) || ',' || (select count(*) from app_b.people), '1,1');
select t.is('다시 로그인하면 새 프로필을 만들 수 있음',
  t.probe(format('insert into infowash.user_profile values (%L, ''새 이름'')', :'both')), 'rows=1');

-- 참조 방식이 달라도, 나중에 생긴 앱이어도 남긴다.
begin;
create schema "New App"; grant usage on schema "New App" to sb_postgres;
create table "New App"."a'b" ("User Id" uuid references auth.users on delete set null) partition by hash ("User Id");
create table "New App".p0 partition of "New App"."a'b" for values with (modulus 1, remainder 0);
grant select on all tables in schema "New App" to sb_postgres;
insert into "New App"."a'b" values (:'late');
create table "New App".by_phone (phone text references auth.users(phone));
grant select on "New App".by_phone to sb_postgres;
update auth.users set phone = 'p' where id = :'late';
set local role service_role;
select t.is('새 앱, SET NULL, 파티션, 특이한 이름', t.used(:'late'), 'true');
reset role; delete from "New App"."a'b"; set local role service_role;
select t.is('id가 아닌 열을 참조, 행 없음', t.used(:'late'), 'false');
reset role; insert into "New App".by_phone values ('p'); set local role service_role;
select t.is('id가 아닌 열을 참조, 행 있음', t.used(:'late'), 'true');
rollback;

-- ── 4. 권한과 확인 실패 ─────────────────────────────────────────────────────
select t.denied(r || ' ' || f, format('set local role %I; select infowash.%I(%L)', r, f, :'both'), '42501')
from unnest(array['anon', 'authenticated']) r, unnest(array['delete_account_used_elsewhere', 'delete_account_finish']) f;
reset role;
create function t.stops(what text, state text) returns void language plpgsql as $$ begin
  set local role service_role;
  perform t.denied('[확인 실패] ' || what || ': 확인', 'select t.used(''55555555-5555-4555-8555-555555555555'')', state);
  perform t.denied('[확인 실패] ' || what || ': 마지막', 'select t.finish(''55555555-5555-4555-8555-555555555555'')', state);
  reset role;
  perform t.is('[확인 실패] ' || what || ': 계정 남음', t.has('55555555-5555-4555-8555-555555555555'), 'true');
end $$;
delete from infowash.user_profile where id = :'late';
begin;
create schema closed; create table closed.users (id uuid references auth.users on delete cascade);
select t.stops('읽을 수 없는 앱', '42501');
rollback;
begin;
create table app_a.hidden (id uuid references auth.users on delete cascade);
insert into app_a.hidden values (:'late');
alter table app_a.hidden enable row level security;
grant select on app_a.hidden to sb_postgres;
alter role sb_postgres nobypassrls;
select t.stops('접근 규칙에 가림', '42501');
rollback;
set role service_role;
select t.denied('null 사용자: 확인', 'select t.used(null)', 'P0001');
select t.denied('null 사용자: 마지막', 'select t.finish(null)', 'P0001');
begin isolation level repeatable read;
select t.denied('다른 격리 수준: 확인', format('select t.used(%L)', :'late'), 'P0001');
select t.denied('다른 격리 수준: 마지막', format('select t.finish(%L)', :'late'), 'P0001');
rollback;
reset role;
-- 다른 앱 표가 잠겨 있으면 3초 뒤 멈춘다.
\! ($PSQL -c "begin; lock table app_b.people in access exclusive mode; select pg_sleep(8)" > /dev/null 2>&1 &); sleep 1
select t.stops('잠긴 표', '55P03');
select pg_sleep(3) \g /dev/null

-- 같은 접속에 시스템 카탈로그와 이름이 같은 임시 표가 있어도 결과가 같다(계획이 남지 않은 새 접속에서 본다).
\! for c in pg_constraint pg_class pg_namespace pg_attribute; do cols='*'; [ $c != pg_attribute ] || cols='attrelid, attname, attnum'; $PSQL -c "begin; create temp table $c as select $cols from pg_catalog.$c limit 0; grant select on $c to public; set local role service_role" -c "select '$c', t.used('22222222-2222-4222-8222-222222222222'), t.finish('22222222-2222-4222-8222-222222222222')" -c "reset role" -c "select count(*) from app_a.members" -c "rollback"; done > /tmp/temp.txt 2>&1
\set out `tr '\n' ' ' < /tmp/temp.txt`
select t.is('같은 이름의 임시 표가 있어도 결과가 같음', trim(:'out'),
  'pg_constraint|true|kept 1 pg_class|true|kept 1 pg_namespace|true|kept 1 pg_attribute|true|kept 1');

-- ── 5. 확인과 삭제 사이의 가입 ──────────────────────────────────────────────
-- 가입이 먼저: 아직 커밋되지 않은 가입을 기다렸다가 남긴다.
\! ($PSQL -c "begin; insert into app_b.people values ('55555555-5555-4555-8555-555555555555'); select pg_sleep(2); commit" > /dev/null 2>&1 &); sleep 1
set role service_role;
select t.is('[겹침] 커밋 전 가입은 확인에 안 보임', t.used(:'late'), 'false');
select t.is('[겹침] 가입이 먼저면 기다렸다가 남김', t.finish(:'late'), 'kept');
reset role;
select t.is('[겹침] 가입 자료 남음', count(*)::text, '1') from app_b.people where id = :'late';
delete from app_b.people where id = :'late';
-- 이미 행이 있는 표에 외래키를 다는 중: 끝나기를 기다렸다가 그 외래키를 보고 남긴다.
set role sb_postgres;
create table app_a.legacy (uid uuid);
insert into app_a.legacy values (:'late');
reset role;
\! ($PSQL -c "begin; alter table app_a.legacy add foreign key (uid) references auth.users on delete cascade; select pg_sleep(2); commit" > /dev/null 2>&1 &); sleep 1
set role service_role;
select t.is('[외래키 추가 중] 커밋 전에는 확인에 안 보임', t.used(:'late'), 'false');
select t.is('[외래키 추가 중] 기다렸다가 남김', t.finish(:'late'), 'kept');
reset role;
select t.is('[외래키 추가 중] 그 앱 자료 남음', count(*)::text, '1') from app_a.legacy;
drop table app_a.legacy;
-- 삭제가 먼저: 뒤에 온 가입은 기다렸다가 외래키 오류가 난다. 만들어진 자료가 소리 없이 지워지는 일은 없다.
begin;
set local role service_role;
select t.is('[겹침] 삭제가 먼저', t.finish(:'late'), 'deleted');
-- 잠금을 쥔 동안에도 다른 사람의 가입, 로그인, 로그아웃은 기다리지 않는다.
\! $PSQL -c "set lock_timeout = '500ms'; begin; insert into auth.users values ('66666666-6666-4666-8666-666666666666'); insert into auth.sessions values ('66666666-6666-4666-8666-666666666666'); update auth.users set phone = 'x' where id = '22222222-2222-4222-8222-222222222222'; insert into auth.sessions values ('22222222-2222-4222-8222-222222222222'); delete from auth.sessions where user_id = '22222222-2222-4222-8222-222222222222'; insert into app_b.people values ('66666666-6666-4666-8666-666666666666'); rollback; select 'free'" > /tmp/login.txt 2>&1
\set out `cat /tmp/login.txt`
select t.is('[잠금] 다른 사람의 가입과 로그인은 그대로 됨', :'out', 'free');
\! ($PSQL -c "insert into app_b.people values ('55555555-5555-4555-8555-555555555555')" > /tmp/join.txt 2>&1; echo done >> /tmp/join.txt) & sleep 1; cat /tmp/join.txt > /tmp/join_before.txt
\set waiting `cat /tmp/join_before.txt`
select t.is('[겹침] 뒤에 온 가입은 기다림', :'waiting', '');
commit;
select pg_sleep(1) \g /dev/null
\set out `cat /tmp/join.txt`
select t.is('[겹침] 뒤에 온 가입은 외래키 오류', (:'out' like '%23503%done%')::text, 'true');

-- ── 6. 되돌리기 ─────────────────────────────────────────────────────────────
\! grep -E '^--   drop function' $F | sed 's/^-- *//' > /tmp/revert.sql
set role sb_postgres;
\i /tmp/revert.sql
reset role;
select t.is('되돌린 뒤 함수 없음', count(*)::text, '0') from pg_proc where proname like 'delete_account_%';
\echo ALL OK shared
