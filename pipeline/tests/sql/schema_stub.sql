-- CI 용 최소 스키마(운영 infowash 스키마를 PostgREST OpenAPI 로 확인한 컬럼 기준, 2026-12-01). 운영에 적용하지 말 것.
create extension if not exists postgis;
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key);
create schema if not exists infowash;
create table infowash.car_wash (
  id uuid primary key default gen_random_uuid(),
  name text not null, address text not null, road_address text,
  lat double precision not null, lng double precision not null,
  location public.geography(Point, 4326),
  phone text, open_hours text, bay_count integer default 0, price_info text,
  has_vacuum boolean default false, has_air_gun boolean default false, has_mat_wash boolean default false,
  has_toilet boolean default false, has_waiting boolean default false, images text[],
  source text default 'USER', status text default 'ACTIVE', reported_count integer default 0,
  created_at timestamptz default now(), updated_at timestamptz default now(),
  kakao_id text unique, place_url text, external_id text, car_wash_type text
);
alter table infowash.car_wash add constraint car_wash_status_old check (status in ('ACTIVE', 'INACTIVE'));
create unique index car_wash_external_id_idx on infowash.car_wash(external_id) where external_id is not null;
create table infowash.review (id uuid primary key default gen_random_uuid(), car_wash_id uuid references infowash.car_wash(id),
  user_id uuid, content text, created_at timestamptz default now());
create table infowash.favorite (id uuid primary key default gen_random_uuid(), user_id uuid,
  car_wash_id uuid references infowash.car_wash(id), created_at timestamptz default now(), unique (user_id, car_wash_id));
create table infowash.report (id uuid primary key default gen_random_uuid(), car_wash_id uuid references infowash.car_wash(id),
  user_id uuid, type text not null, data jsonb, status text default 'PENDING', created_at timestamptz default now());
