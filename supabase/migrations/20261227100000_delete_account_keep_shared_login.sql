-- 같은 프로젝트의 다른 앱도 쓰는 사람은 계정 삭제 때 로그인 계정(auth.users)을 남기기 위한 함수 두 개.
-- 함수(delete-account)를 배포하기 전에 먼저 적용한다. 새 함수만 더하므로 먼저 적용해도 기존 동작은 바뀌지 않는다.
-- 되돌리기(이 함수를 부르지 않는 판으로 delete-account를 먼저 되돌린 뒤에만):
--   drop function infowash.delete_account_finish(uuid);
--   drop function infowash.delete_account_used_elsewhere(uuid);
--
-- service_role에는 다른 앱 표의 권한을 주지 않는다. 만든 역할(postgres)의 권한으로 돌면서
-- 참/거짓과 결과 한 단어만 돌려주고(security definer), service_role만 부를 수 있다.
-- row_security = off: 접근 규칙에 가려 "없음"으로 보일 상황이면 빈 결과 대신 오류가 난다.
-- search_path에는 pg_temp를 맨 뒤에 적는다(PostgreSQL 문서의 security definer 권장 방식).

begin;

-- 다른 앱이 이 사람의 로그인 계정을 쓰고 있는가.
-- auth.users를 참조하는 외래키를 카탈로그에서 찾는다. 새 앱이 생겨도 고칠 것이 없고, 표가 없으면 볼 것도 없다.
-- 하나라도 읽지 못하면 오류다. 부르는 쪽은 아무것도 지우지 않고 멈춘다.
create or replace function infowash.delete_account_used_elsewhere(p_user_id uuid)
returns boolean
language plpgsql stable security definer
set search_path = pg_catalog, pg_temp set row_security = off set lock_timeout = '3s'
as $$
declare
  fk record;
  used boolean;
begin
  if p_user_id is null then
    raise exception 'p_user_id is required';
  end if;
  -- 마지막 단계가 거절할 격리 수준이면 자료를 지우기 전인 여기서 멈춘다.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'delete_account_used_elsewhere requires read committed';
  end if;
  for fk in
    select format('%I.%I', n.nspname, r.relname) as tbl,
      (select string_agg(format('r.%I = u.%I', ra.attname, ua.attname), ' and ')
        from unnest(c.conkey, c.confkey) k(r_att, u_att)
        join pg_catalog.pg_attribute ra on ra.attrelid = c.conrelid and ra.attnum = k.r_att
        join pg_catalog.pg_attribute ua on ua.attrelid = c.confrelid and ua.attnum = k.u_att) as matches
    from pg_catalog.pg_constraint c
    join pg_catalog.pg_class r on r.oid = c.conrelid
    join pg_catalog.pg_namespace n on n.oid = r.relnamespace
    where c.contype = 'f' and c.confrelid = 'auth.users'::regclass
      and c.conparentid = 0                       -- 파티션은 부모 표에서 한 번만 본다
      and n.nspname not in ('infowash', 'auth')
    order by 1
  loop
    execute format('select exists (select 1 from %s r join auth.users u on %s where u.id = $1)', fk.tbl, fk.matches)
      into used using p_user_id;
    if used then return true; end if;
  end loop;
  return false;
end $$;

-- 마지막 단계. 다시 확인하고, 다른 앱이 쓰지 않을 때만 로그인 계정을 지운다. 'deleted' 또는 'kept'.
-- 확인과 삭제 사이에 다른 앱에 가입하는 경우: 계정 행을 먼저 잠근다. 외래키가 있는 표에 넣는 일은 이 잠금을 기다린다.
--   먼저 넣고 있던 가입은 끝나기를 기다렸다가 보므로 'kept', 나중에 온 가입은 계정이 지워진 뒤 외래키 오류가 난다.
create or replace function infowash.delete_account_finish(p_user_id uuid)
returns text
language plpgsql volatile security definer
set search_path = pg_catalog, pg_temp set row_security = off set lock_timeout = '3s'
as $$
begin
  if p_user_id is null then
    raise exception 'p_user_id is required';
  end if;
  -- 다른 격리 수준에서는 잠금을 기다리는 동안 들어온 행이 확인에 보이지 않는다.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'delete_account_finish requires read committed';
  end if;
  -- 다른 앱이 외래키를 다는 중이면 끝나기를 기다렸다가 그 외래키까지 본다. 로그인과 가입이 쓰는 잠금과는 겹치지 않는다.
  lock table auth.users in row exclusive mode;
  perform 1 from auth.users u where u.id = p_user_id for update;
  if not found then return 'deleted'; end if;     -- 다른 기기에서 먼저 끝냄
  if infowash.delete_account_used_elsewhere(p_user_id) then return 'kept'; end if;
  delete from auth.users u where u.id = p_user_id;
  if not found then
    raise exception 'auth user was not deleted';
  end if;
  return 'deleted';
end $$;

revoke all on function infowash.delete_account_used_elsewhere(uuid) from public, anon, authenticated;
revoke all on function infowash.delete_account_finish(uuid) from public, anon, authenticated;
grant execute on function infowash.delete_account_used_elsewhere(uuid) to service_role;
grant execute on function infowash.delete_account_finish(uuid) to service_role;

-- 만든 역할의 권한이 모자라면 여기서 전체가 취소된다. 없는 사용자로 불러 보므로 지워지는 것은 없다.
do $$
begin
  if not has_table_privilege('auth.users', 'DELETE') then
    raise exception 'role % cannot delete from auth.users', current_user using errcode = '42501';
  end if;
  perform infowash.delete_account_used_elsewhere(gen_random_uuid());
  perform infowash.delete_account_finish(gen_random_uuid());
end $$;

notify pgrst, 'reload schema';

commit;
