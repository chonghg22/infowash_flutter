-- 계정 삭제 때 다른 앱이 쓰는 카카오 연결을 끊지 않기 위한 함수.
-- 20261227100000을 적용한 뒤, 함수(delete-account)를 배포하기 전에 적용한다.
--   먼저 적용하면 배포할 때까지 두 기기에서 거의 동시에 삭제한 사람의 두 번째 요청이 500이 된다(계정은 첫 요청에서 지워졌다).
--   바로 이어서 배포한다.
-- 되돌리기(delete-account를 먼저 되돌린 뒤에만):
--   drop function infowash.delete_account_kakao_in_use(text);
--   그리고 20261227100000_delete_account_keep_shared_login.sql을 다시 실행한다('gone'이 없는 판으로 돌아간다).

begin;

-- 다른 앱이 이 카카오 회원번호로 가입한 사람을 적어 두고 있는가.
-- sharevault는 Supabase의 카카오 로그인을 쓰지 않고 이메일 계정을 따로 만들어, 로그인 계정으로는 같은 사람인지 알 수 없다.
-- 회원번호를 따로 적는 앱이 더 생기면 여기에 그 표를 더한다. 표나 열이 없어지면 오류이고, 부르는 쪽은 연결을 끊지 않는다.
-- 회원번호 열의 형식과 상관없이 글자로 비교한다. 숫자로 바꾸지 않으므로 이상한 값도 오류 메시지에 남지 않는다.
create or replace function infowash.delete_account_kakao_in_use(p_kakao_id text)
returns boolean
language plpgsql stable security definer
set search_path = pg_catalog, pg_temp set row_security = off set lock_timeout = '3s'
as $$
begin
  if p_kakao_id is null then
    raise exception 'p_kakao_id is required';
  end if;
  return exists (select 1 from sharevault.profiles p where p.kakao_id::text = p_kakao_id);
end $$;

-- 마지막 단계. 다시 확인하고, 다른 앱이 쓰지 않을 때만 로그인 계정을 지운다. 'deleted', 'kept', 'gone'(계정이 이미 없음).
-- 20261227100000과 다른 곳은 'gone' 하나다. 지운 쪽만 연결을 끊게 한다. 그 사이 같은 사람이 다시 가입했으면 새 계정의 연결이기 때문이다.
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
  if not found then return 'gone'; end if;        -- 다른 기기에서 먼저 끝냄
  if infowash.delete_account_used_elsewhere(p_user_id) then return 'kept'; end if;
  delete from auth.users u where u.id = p_user_id;
  if not found then
    raise exception 'auth user was not deleted';
  end if;
  return 'deleted';
end $$;

revoke all on function infowash.delete_account_kakao_in_use(text) from public, anon, authenticated;
grant execute on function infowash.delete_account_kakao_in_use(text) to service_role;
-- create or replace는 권한을 그대로 둔다. 처음 만들어지는 환경을 위해 다시 적는다.
revoke all on function infowash.delete_account_finish(uuid) from public, anon, authenticated;
grant execute on function infowash.delete_account_finish(uuid) to service_role;

-- 표를 읽지 못하거나 앞 SQL이 없으면 여기서 전체가 취소된다. 없는 사용자와 번호로 불러 보므로 바뀌는 것은 없다.
do $$
begin
  perform infowash.delete_account_kakao_in_use('0');
  if infowash.delete_account_finish(gen_random_uuid()) is distinct from 'gone' then
    raise exception 'delete_account_finish did not return gone';
  end if;
end $$;

notify pgrst, 'reload schema';

commit;
