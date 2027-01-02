# 세차장 데이터 월간 업데이트 파이프라인 (`pipeline/carwash`)

행정안전부 세차장정보(data.go.kr 15155084)를 매월 받아 `infowash.car_wash`와 비교하고, 오너 승인(PR 머지)을 받은 변경만 반영한다.
표준 라이브러리만 사용한다(Python 3.11+).

```
[1 수집]  collect   API 전체 페이지(서비스키) 또는 같은 원천의 전국 CSV(키 불필요). 대표자명(RPRSV_NM) 제거
[2 정리]  normalize 기존 셀프 판정 규칙 + 오너 규칙(주유소 부속 제외) + 전화·운영시간·공백 정규화
[3 비교]  diff      관리번호 → (바뀐 경우) 도로명 주소 또는 좌표 100m + 상호 유사로 같은 곳 판정 → 신규/폐업/변경/확인 필요/보강
[4 보고]  report    data/carwash/releases/<YYYY-MM>/{report.md, changes.csv, plan.json} → PR
[5 승인]  PR 머지 (hold 항목은 plan.json 에서 decision 을 apply 로 바꿔야 반영)
[6 반영]  apply     Environment 'carwash-apply' 승인 → DB 함수가 스냅숏 + 반영을 한 트랜잭션으로
[7 롤백]  rollback  최근 release 를 스냅숏으로 복원
```

## 판정 규칙
| 구분 | 조건 | 기본 결정 |
|---|---|---|
| 신규 | 원본에 있고 기존 행과 매칭 안 됨 | apply (insert) |
| 폐업 | 원본에서 **두 달 연속** 사라짐(직전 반영과 다른 달이고 21일 이상 지남) | apply (`status='CLOSED'`, 삭제 안 함) |
| 변경 | 이름·주소·전화·운영시간·유형·좌표(50m 초과) 차이 | apply (바뀐 필드만, `locked_fields` 제외) |
| 확인 필요 | 한 달 사라짐(누락 횟수만 기록) / 좌표 1km 초과 이동 / 같은 자리 다른 상호 / 기존 행과 중복 의심 / 제외 규칙에 새로 걸림 / 폐업·제외 후 재등장 / 같은 곳이 다른 관리번호로 이미 있음(중복) / 지자체 단위 누락 의심 / 신규인데 임시 좌표 | hold (누락 기록만 apply) |
| 보강 | 관리번호만 바뀜, 빈 메타 필드 채움 | apply (화면 변화 없음) |

- 원본에는 영업상태(폐업) 필드가 없다(2026-12 API·CSV 확인). 그래서 폐업은 '사라짐'으로만 판정한다.
- 관리번호(MNG_NO)는 지자체 재등록 때 바뀐다(2026-03 수집본 1,810건 중 약 500~700건). external_id 만으로 비교하면 같은 곳이 폐업+신규로 잡힌다.
- 사라진 행이 기존 대비 10%를 넘으면 부분 수집으로 보고 diff 를 중단한다. 수집은 한 페이지라도 실패하면 전체 실패.
- API 가 정상 응답으로 빈 목록이나 일부만 주는 페이지가 있다(2026-12-04 실행). 예상 건수보다 적은 페이지는 끝까지 돈 뒤 30·60·120·240초 간격으로 그 페이지만 다시 요청하고, 그래도 부족하면 페이지 번호와 받은 건수를 남기고 전체 실패. 수집 상한 70분, 작업 제한 90분.
- 누락 횟수는 반영할 때마다 1씩 는다. 같은 달에 다시 돌리거나 직전 반영에서 21일이 안 지났거나 직전 반영 시점(`data_release`)을 읽지 못하면 폐업을 전부 보류한다.
- 한 지자체에서 3곳 이상, 기존의 30% 이상이 한꺼번에 사라지거나 그 지자체 코드의 원본이 0건이면 폐업을 보류한다.
- 사라진 행과 같은 곳(도로명·상호)이 이미 다른 관리번호 행으로 있으면 폐업이 아니라 중복이다. `merge_car_wash` 로 병합해야 리뷰·즐겨찾기가 옮겨진다.
- 자동 폐업이 기존 행의 2.5%(10곳 이하는 예외)를 넘으면 폐업만 전부 보류한다. 신규·변경은 원본에 있는 행이라 누락의 영향을 받지 않는다. 보류한 곳은 다음 달에도 다시 세어져 저절로 풀리지 않는다. 사람이 확인하고 `decide` 로 승인해야 하며, 방법은 그달 보고서에 나온다.
- 같은 곳 판정의 지역은 시도+시군구를 단어 단위로 비교한다(예전 시도 이름·줄임말과 2026-07 에 바뀐 인천 구 이름은 맞춰 봄). 관리번호의 지자체 코드가 같으면 주소에 시군구가 없어도 같은 시군구로 본다. 도로명은 '중앙로 131번길 15'와 '중앙로131번길 15'를 같게 본다.
- 시도 없이 길·동 이름이나 시군구로 시작하는 주소는 원본의 시도·시군구 칸(`CTPV_NM`, `SGG_NM`)으로 앞을 채운다. 앱은 주소 첫 낱말로 지역을 나눈다. 시도 이름이 깨져 있으면 그대로 둔다.
- 좌표 없는 원본도 도로명·지번·전화·상호로 견준다. 사라진 행과 맞으면 폐업·누락 기록 대신 보류한다. 같은 도로명에 상호만 다른 세차장이 있어도 폐업을 보류한다. 좌표 없는 원본이 10%를 넘으면 중단.
- 신규 좌표가 시군구 원본 좌표의 중앙값에서 자치구 15km, 시·군 30km 넘게 떨어지면 보류한다.
- 도로명이 실제로 바뀌거나, 도로명 칸에 옛 지번이 든 채 지번만 고쳐지면 보류한다.
- 원본 칸이 비어 있으면 기존 값을 지우지 않는다. 지번이 비어 시군구만 있을 때도 기존 지번 주소를 둔다. 그대로 둔 칸은 report.md 에 관리번호와 칸 이름만 적는다.
- 한 좌표에 도로명 주소가 3개 이상 다르게 몰려 있으면 지자체 임시 좌표로 본다. 그 좌표로는 같은 곳 판정도, 좌표 갱신도 하지 않는다.
- API 수집이 끝내 실패하면(`--source auto`) 같은 원천의 전국 CSV 로 한 번 더 받는다. API 건수의 99% 미만이거나 저장소의 직전 release 원본 건수의 95% 미만이면 전체 실패.
- 기존 DB 를 다 읽지 못하면(행 수 불일치·0건) 중단한다. 이미 반영된 release id 로는 비교를 만들지 않는다. 롤백한 release 를 다시 반영할 때도 새 id(예: `2027-01-2`)를 쓴다.
- 실행 산출물과 PR 은 공개된다. 앱 제보는 종류별 건수만 담고, 미공개 사용자 등록 행은 담지 않는다.
- 보호 필드: `has_*`, `bay_count`, `price_info`, `images` 는 절대 쓰지 않는다. 행별 `locked_fields` 에 적힌 필드도 덮어쓰지 않는다.
- 셀프세차장인지 사람이 확인한 행은 `locked_fields` 에 `self_wash` 를 넣는다. 매달 나오던 '셀프 아님' 보류가 나오지 않고 값은 계속 갱신된다. 관리번호가 바뀌어도 이어진다. 주유소 부속 규칙과 누락·폐업 판정은 그대로 적용한다.
  `update infowash.car_wash set locked_fields = array_append(locked_fields, 'self_wash') where id = '<id>' and not 'self_wash' = any(locked_fields);` (오너 승인 후)
- `source` 가 `PUBLIC` 이 아닌 행은 누락·폐업으로 세지 않는다. 상가정보에서 온 행(`SBIZ`)은 분기 자료로 따로 확인해야 한다.

## 명령
```sh
python -m pipeline.carwash collect --source auto --out work/raw.json        # DATA_GO_KR_SERVICE_KEY 있으면 API
python -m pipeline.carwash export --out work/existing.json                   # SUPABASE_URL + SUPABASE_ANON_KEY (읽기)
python -m pipeline.carwash diff --raw work/raw.json --existing work/existing.json --release 2026-12 --out-dir data/carwash/releases/2026-12
python -m pipeline.carwash decide --plan data/carwash/releases/2026-12/plan.json --decision apply --reason-prefix "원본에 있으나 제외 규칙"
python -m pipeline.carwash apply --plan data/carwash/releases/2026-12/plan.json [--dry-run]   # SUPABASE_SERVICE_KEY
python -m pipeline.carwash rollback --release 2026-12

# dry-run: 저장소 scripts/car_wash_public.json 을 기존 데이터로
python -m pipeline.carwash existing-from-legacy --out work/existing_legacy.json
python -m pipeline.carwash diff --raw work/raw.json --existing work/existing_legacy.json --release dryrun --out-dir work/dryrun

# 선행 ①② (쓰기 없음, 검토 CSV + SQL 생성)
python -m pipeline.carwash prep-backfill --existing work/existing.json --out-dir work/prep
python -m pipeline.carwash prep-dedupe --existing work/existing.json --out-dir work/prep

python -m unittest discover -s pipeline/tests -t .    # PG_DSN 이 있으면 SQL 통합 테스트도
```

## 선행(1회) 작업 — 운영 적용은 오너 승인 후
1. `supabase/checks/carwash_pipeline_precheck.sql` 실행(읽기 전용) → 지도 RPC 가 `status='ACTIVE'` 만 반환하는지 확인(④)
2. `supabase/migrations/20261201000000_carwash_pipeline.sql` (③ 유니크 인덱스, ④ CLOSED/EXCLUDED/MERGED 허용, 스냅숏·반영·롤백·병합 함수)
3. ① `prep-backfill` 의 `backfill.sql` (external_id 백필)
4. ② `prep-dedupe` 의 `dedupe.sql` (high 만 실행문, review 는 주석 — 검토 후)
5. diff PR 승인(머지) → apply

## 카카오에서 온 행
카카오 장소 자료는 더 받지 않고, 남은 행은 앱에서 숨긴다. 숨긴 행이 다시 보이지 않게 하는 장치는 둘이다(운영 적용은 오너 승인 후).

1. `supabase/migrations/20270103000000_carwash_keep_kakao_hidden.sql`: 롤백은 카카오 행을 건드리지 않고, 공공 행에서 지운 카카오 전화·도로명도 다시 넣지 않는다. 병합 취소는 카카오 행을 `HIDDEN` 으로 되돌린다. 롤백은 `locked_fields` 에 적힌 칸도 되돌리지 않는다.
2. `supabase/manual/carwash_no_visible_kakao.sql`: 보이는 카카오 행을 DB 가 거절한다. 카카오 행 정리가 끝난 뒤에만 적용할 수 있다. 적용 순서는 파일 머리에 있다.

## 중복 병합 되돌리기
`prep-dedupe --tier1` 의 `apply.sql` 은 병합 직전 상태를 `infowash_backup` 에 복사한다. `car_wash` 는 행 전체, `review`·`favorite`·`report` 는 `id` 와 `car_wash_id` 만이다. 이용자의 글과 계정 식별값은 복사하지 않는다. 계정을 삭제해도 복사본에 남기 때문이다.

- 보통: 같이 만들어진 `rollback.sql`.
- 최후 수단(병합 기록이 꼬였을 때): 아래 SQL. `:suffix` 는 복사본 이름의 끝부분, `:batch` 는 병합 이름으로 바꾼다. 병합이 지운 즐겨찾기는 병합 기록(`deleted_favorites`)에서 되살리고, 그 사이 계정을 삭제한 사람의 것은 되살리지 않는다.
  ```sql
  begin;
  -- 병합 뒤 생긴 리뷰·즐겨찾기·제보는 남기고, 병합이 옮긴 것만 원래 car_wash_id 로
  update infowash.review r set car_wash_id = b.car_wash_id from infowash_backup.review_:suffix b
   where r.id = b.id and r.car_wash_id is distinct from b.car_wash_id;
  update infowash.favorite f set car_wash_id = b.car_wash_id from infowash_backup.favorite_:suffix b
   where f.id = b.id and f.car_wash_id is distinct from b.car_wash_id;
  insert into infowash.favorite
  select f.* from infowash.car_wash_merge_log l,
         jsonb_populate_recordset(null::infowash.favorite, l.deleted_favorites) f
   where l.batch = ':batch' and l.unmerged_at is null
     and exists (select 1 from auth.users u where u.id = f.user_id)
  on conflict do nothing;
  update infowash.report p set car_wash_id = b.car_wash_id from infowash_backup.report_:suffix b
   where p.id = b.id and p.car_wash_id is distinct from b.car_wash_id;
  -- keep 쪽 kakao_id 를 먼저 원래대로(유니크), 그다음 drop 행 전체 칸을 원래대로
  update infowash.car_wash c set kakao_id = b.kakao_id, place_url = b.place_url, phone = b.phone,
         open_hours = b.open_hours, road_address = b.road_address, price_info = b.price_info, bay_count = b.bay_count,
         has_vacuum = b.has_vacuum, has_air_gun = b.has_air_gun, has_mat_wash = b.has_mat_wash,
         has_toilet = b.has_toilet, has_waiting = b.has_waiting, images = b.images
    from infowash_backup.car_wash_:suffix b, infowash.car_wash_merge_log l
   where l.batch = ':batch' and l.unmerged_at is null and c.id = l.keep_id and b.id = l.keep_id;
  update infowash.car_wash c set status = case when b.source = 'KAKAO' then 'HIDDEN' else b.status end, merged_into = b.merged_into, closed_at = b.closed_at,
         kakao_id = b.kakao_id
    from infowash_backup.car_wash_:suffix b, infowash.car_wash_merge_log l
   where l.batch = ':batch' and l.unmerged_at is null and c.id = l.drop_id and b.id = l.drop_id;
  update infowash.car_wash_merge_log set unmerged_at = now() where batch = ':batch' and unmerged_at is null;
  commit;
  ```

## GitHub 설정(값은 저장소에 넣지 않음)
| 이름 | 종류 | 쓰는 곳 |
|---|---|---|
| `DATA_GO_KR_SERVICE_KEY` | Repository secret (선택) | carwash-monthly 수집. 없으면 전국 CSV 경로 |
| `SUPABASE_URL`, `SUPABASE_ANON_KEY` | Repository secret | carwash-monthly (읽기) |
| `SUPABASE_URL`, `SUPABASE_SERVICE_KEY` | Environment `carwash-apply` secret | carwash-apply / carwash-rollback |
| Environment `carwash-apply` | Required reviewers = 오너 | DB 쓰기 전 승인 |
| Settings → Actions → "Allow GitHub Actions to create and approve pull requests" | 체크 | diff PR 생성 |
