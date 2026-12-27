-- 본인 사진만 찾는 함수의 시험. 빈 임시 Postgres에서만 돌린다(sql_test.sh).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

-- ── Supabase 흉내 ───────────────────────────────────────────────────────────
create role anon; create role authenticated; create role service_role bypassrls;
create schema storage; create schema infowash;
grant usage on schema storage, infowash to anon, authenticated, service_role;
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text,
  owner uuid, owner_id text, unique (bucket_id, name));
alter table storage.objects enable row level security;
create table storage.buckets (id text primary key, versioning_status text not null default 'DISABLED');
alter table storage.buckets enable row level security;
insert into storage.buckets values ('review-images'), ('other');
grant select on all tables in schema storage to anon, authenticated, service_role;

\ir sql_helpers.sql
\set me '11111111-1111-4111-8111-111111111111'
\set you '22222222-2222-4222-8222-222222222222'
\set wash '33333333-3333-4333-8333-333333333333'
insert into storage.objects (bucket_id, name, owner, owner_id) values
  ('review-images', :'wash' || '/1.jpg', :'me', :'me'),
  ('review-images', :'wash' || '/2.jpg', :'me', null),            -- owner_id가 없던 때의 객체
  ('review-images', :'wash' || '/3.jpg', null, null),             -- 소유자 모름
  ('review-images', :'wash' || '/4.jpg', :'me', :'you'),       -- 두 열이 다르면 owner_id
  ('review-images', :'wash' || '/5.jpg', :'you', :'you'),
  ('other', :'wash' || '/6.jpg', :'me', :'me');

-- ── 소유자 조회 함수 ──────────────────────────────────────────────────
\i /repo/migrations/20261226100000_delete_account_owned_photos.sql
\i /repo/migrations/20261226100000_delete_account_owned_photos.sql
set role service_role;
select t.is('본인 사진만', infowash.delete_account_owned_photos(:'me')::text,
  format('{%s/1.jpg,%s/2.jpg}', :'wash', :'wash'));
select t.is('개수 제한', cardinality(infowash.delete_account_owned_photos(:'me', 1))::text, '1');
select t.is('모르는 사용자', infowash.delete_account_owned_photos(:'wash')::text, '{}');
select t.denied('null 사용자', 'select infowash.delete_account_owned_photos(null)', 'P0001');
reset role;
set role authenticated;
select t.denied('일반 사용자는 호출 못 함', format('select infowash.delete_account_owned_photos(%L)', :'me'), '42501');
reset role; set role anon;
select t.denied('비로그인은 호출 못 함', format('select infowash.delete_account_owned_photos(%L)', :'me'), '42501');
reset role;
alter role service_role nobypassrls;
set role service_role;
select t.denied('RLS에 가리면 빈 목록 대신 오류',
  format('select infowash.delete_account_owned_photos(%L)', :'me'), 'P0001');
reset role;
alter role service_role bypassrls;
begin;
update storage.buckets set versioning_status = 'SUSPENDED' where id = 'review-images';
set local role service_role;
select t.denied('버전 보관을 켠 적이 있으면 목록 대신 오류',
  format('select infowash.delete_account_owned_photos(%L)', :'me'), 'P0001');
rollback;
begin;
alter table storage.buckets drop column versioning_status;
set local role service_role;
select t.is('버전 보관 열이 없어도 동작', cardinality(infowash.delete_account_owned_photos(:'me'))::text, '2');
rollback;
begin;
alter table storage.objects drop column owner;
set local role service_role;
select t.is('owner 열이 없어져도 동작', infowash.delete_account_owned_photos(:'me')::text, format('{%s/1.jpg}', :'wash'));
rollback;

begin;
create temp table objects as select * from storage.objects limit 0;
create temp table buckets as select * from storage.buckets limit 0;
grant select on pg_temp.objects, pg_temp.buckets to public;
set local role service_role;
select t.is('같은 이름의 임시 표가 있어도 결과가 같음', cardinality(infowash.delete_account_owned_photos(:'me'))::text, '2');
rollback;

begin;
create domain pg_temp.text as varchar(1);
grant usage on type pg_temp.text to public;
set local role service_role;
select t.is('같은 이름의 임시 자료형이 있어도 결과가 같음', cardinality(infowash.delete_account_owned_photos(:'me'))::pg_catalog.text, '2');
rollback;

-- ── 되돌리기 ────────────────────────────────────────────────────────────────
\! sed -n 's/^-- 되돌리기: //p' /repo/migrations/20261226100000_delete_account_owned_photos.sql > /tmp/revert.sql
\i /tmp/revert.sql
select t.is('되돌린 뒤 함수 없음', count(*)::text, '0') from pg_proc where proname like 'delete_account_%';
\echo ALL OK photos
