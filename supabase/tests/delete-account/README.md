# 계정 삭제 시험

`supabase/functions/delete-account`와 `delete_account_*` SQL을 시험한다. 실제 Supabase에는 접속하지 않는다.

```sh
# 함수: 가짜 Supabase 위에서 index.ts를 그대로 돌린다. Node 22.18 이상, 설치할 것 없음
node --test supabase/tests/delete-account/*.mjs

# SQL: 네트워크를 끊은 임시 Postgres 컨테이너에서 돌리고 끝나면 지운다
docker pull postgres:17-alpine   # 처음 한 번
sh supabase/tests/delete-account/sql_test.sh          # 전부
sh supabase/tests/delete-account/sql_test.sh shared   # 하나만(photos, shared, kakao)
```

SQL 시험은 시나리오마다 `ALL OK <이름>`이 나와야 한다.

`apple_test.mjs`와 `kakao_test.mjs`는 연결 끊기를 가짜 Apple과 가짜 카카오로 시험한다. 실제 서버에는 접속하지 않는다.

적용 순서: `20261226100000`, `20261227100000`, `20270102000000` SQL을 먼저 적용하고 함수를 배포한다. 앞의 두 SQL이 없으면 함수는 아무것도 지우지 않고 500을 돌려준다. 마지막 SQL이 없으면 계정은 지우고 카카오 연결만 남긴다.
