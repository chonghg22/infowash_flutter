-- delete-account 함수가 본인 사진만 지우도록, 저장소에 기록된 소유자로 사진을 찾는 함수.
-- 함수를 배포하기 전에 먼저 적용한다. 기존 표·정책·데이터는 바꾸지 않는다.
-- 되돌리기: drop function infowash.delete_account_owned_photos(uuid, integer);
--
-- service_role 전용이고 호출한 역할의 권한으로 돈다(security invoker).
-- 소유자는 owner_id로 본다. owner_id가 없던 때의 객체만 예전 열 owner로 본다.
-- (owner 열은 폐기 예정이라, 없어져도 동작하도록 to_jsonb로 읽는다.)
-- 둘 다 비어 있으면 누구 것인지 알 수 없으므로 돌려주지 않는다.

begin;

create or replace function infowash.delete_account_owned_photos(
  p_user_id uuid, p_limit integer default 100)
returns text[]
language plpgsql stable security invoker set search_path = pg_catalog, pg_temp
as $$
begin
  if p_user_id is null then
    raise exception 'p_user_id is required';
  end if;
  -- 접근 규칙에 가려 빈 목록이 나오면 사진이 남은 채 계정이 지워진다. 그 전에 멈춘다.
  if row_security_active('storage.objects') then
    raise exception 'storage.objects is filtered by row level security for role %', current_user;
  end if;
  -- 버전 보관을 켠 적이 있는 버킷은 지워도 옛 판이 남고, 옛 판의 소유자가 지금 사진의 소유자와 다를 수 있다.
  -- 그 처리를 만들기 전에는 지우지 않고 멈춘다. 열이 없는 옛 환경은 버전 보관이 없는 것이다.
  if row_security_active('storage.buckets') or not exists (
    select 1 from storage.buckets b where b.id = 'review-images'
      and coalesce(to_jsonb(b) ->> 'versioning_status', 'DISABLED') = 'DISABLED'
  ) then
    raise exception 'review-images bucket is missing, hidden or has object versioning';
  end if;
  return array(
    select o.name
    from storage.objects o
    where o.bucket_id = 'review-images'
      and coalesce(o.owner_id, to_jsonb(o) ->> 'owner') = p_user_id::text
    order by o.name
    limit least(greatest(coalesce(p_limit, 100), 1), 1000)
  );
end $$;

revoke all on function infowash.delete_account_owned_photos(uuid, integer) from public, anon, authenticated;
grant execute on function infowash.delete_account_owned_photos(uuid, integer) to service_role;

notify pgrst, 'reload schema';

commit;
