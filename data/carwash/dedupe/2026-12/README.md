# 중복 정리 1차 (dedupe-2026-12-tier1) — 적용 준비만, 운영 반영은 오너 승인 후

기준 DB: 운영 `infowash.car_wash` 2026-12-02 읽기 전용 조회(ACTIVE 2,248 = PUBLIC 1,459 + KAKAO 789).
생성: `python -m pipeline.carwash prep-dedupe --existing <export.json> --out-dir data/carwash/dedupe/2026-12 --tier1 dedupe-2026-12-tier1`

## 범위
- 후보: 양쪽 ACTIVE, 100m 이내, 상호 유사 → 467쌍. 그중 `high`(50m 이내 + 상호 포함 관계, 한 행이 한 쌍에만 걸림) 238쌍.
- **1차 = high 이면서 (좌표 같음 0m 또는 상호 일치 또는 전화 일치)** → **171쌍**.
  - 0m 근거만 있고(상호·전화 다름) 도로명 주소도 다른 3쌍은 좌표 오류로 겹친 다른 업소일 수 있어 보류.
- 보류 67쌍: 상호·전화 불일치이고 0m 아님 64, 0m 이지만 주소 다름 3. 다음 차수에서 사람이 판단.
- keep 은 PUBLIC(원본 관리번호로 매달 갱신되는 행) 우선. drop 은 `status='MERGED'`, `merged_into=keep` 으로 숨김(지우지 않음).
- 병합 시 리뷰·즐겨찾기·제보는 keep 으로 옮기고, keep 의 빈 칸만 drop 값으로 채운다(상호·주소·좌표·external_id 는 그대로).

## 적용 순서(오너 승인 후)
1. 마이그레이션 `supabase/migrations/20261202000000_carwash_merge_fix.sql` 적용(함수·병합 기록 테이블만, 데이터 변화 없음).
2. (권장) 로컬 백업: car_wash 만 JSON 으로 `C:\Users\chong\.secrets\infowash-db-backups\<날짜>-pre-dedupe\` 에. 이용자 자료(review·favorite·report)는 로컬에 복사하지 않는다.
3. 적용 직전 다시 `export` → `prep-dedupe --tier1` 을 돌려 `apply.sql` 이 이 폴더와 같은지 확인(DB 가 바뀌었으면 새로 생성).
4. `apply.sql` 실행. 한 트랜잭션:
   - `infowash_backup.{car_wash,review,favorite,report}_dedupe_2026_12_tier1` 에 직전 전체 복사(이미 있으면 실패 → 두 번 적용 방지)
   - 171쌍이 모두 양쪽 ACTIVE 인지 확인, 아니면 전체 취소
   - `merge_car_wash(keep, drop, 'dedupe-2026-12-tier1')` 171번. 하나라도 건너뛰면 전체 취소
   - 결과 확인 후 `{"merged":171,"reviews":4,"favorites":0,"reports":1,"active":2077}` 형태로 출력
5. 확인: ACTIVE 2,248 → 2,077, MERGED 171, 앱 목록 숫자·용산(더워시) 상세의 리뷰 4건.

## 되돌리기
- 보통: `rollback.sql` — 이 batch 의 병합을 나중 것부터 `unmerge_car_wash(drop)` 로 하나씩 되돌린다.
  리뷰·즐겨찾기·제보는 원래 세차장으로, drop 은 ACTIVE(카카오 행은 HIDDEN)·kakao_id 복원, keep 은 병합이 채운 칸만 원래 값으로
  (그 사이 다른 값으로 바뀐 칸은 보존). 한 쌍만 되돌릴 때는 `select infowash.unmerge_car_wash('<drop_id>');`
- 최후 수단(병합 기록이 꼬였을 때): 백업 테이블에서 복원. review·report 복사본은 `id` 와 `car_wash_id` 만 쓰므로 다른 열은 없어도 된다.
  ```sql
  begin;
  -- 병합 뒤 생긴 리뷰·즐겨찾기·제보는 남기고, 병합이 옮긴 것만 원래 car_wash_id 로
  update infowash.review r set car_wash_id = b.car_wash_id from infowash_backup.review_dedupe_2026_12_tier1 b
   where r.id = b.id and r.car_wash_id is distinct from b.car_wash_id;
  update infowash.favorite f set car_wash_id = b.car_wash_id from infowash_backup.favorite_dedupe_2026_12_tier1 b
   where f.id = b.id and f.car_wash_id is distinct from b.car_wash_id;
  insert into infowash.favorite select * from infowash_backup.favorite_dedupe_2026_12_tier1 on conflict do nothing;
  update infowash.report p set car_wash_id = b.car_wash_id from infowash_backup.report_dedupe_2026_12_tier1 b
   where p.id = b.id and p.car_wash_id is distinct from b.car_wash_id;
  -- keep 쪽 kakao_id 를 먼저 원래대로(유니크), 그다음 drop 행 전체 칸을 원래대로
  update infowash.car_wash c set kakao_id = b.kakao_id, place_url = b.place_url, phone = b.phone,
         open_hours = b.open_hours, road_address = b.road_address, price_info = b.price_info, bay_count = b.bay_count,
         has_vacuum = b.has_vacuum, has_air_gun = b.has_air_gun, has_mat_wash = b.has_mat_wash,
         has_toilet = b.has_toilet, has_waiting = b.has_waiting, images = b.images
    from infowash_backup.car_wash_dedupe_2026_12_tier1 b, infowash.car_wash_merge_log l
   where l.batch = 'dedupe-2026-12-tier1' and l.unmerged_at is null and c.id = l.keep_id and b.id = l.keep_id;
  update infowash.car_wash c set status = case when b.source = 'KAKAO' then 'HIDDEN' else b.status end, merged_into = b.merged_into, closed_at = b.closed_at,
         kakao_id = b.kakao_id
    from infowash_backup.car_wash_dedupe_2026_12_tier1 b, infowash.car_wash_merge_log l
   where l.batch = 'dedupe-2026-12-tier1' and l.unmerged_at is null and c.id = l.drop_id and b.id = l.drop_id;
  update infowash.car_wash_merge_log set unmerged_at = now() where batch = 'dedupe-2026-12-tier1' and unmerged_at is null;
  commit;
  ```
- 월간 diff 는 MERGED 행을 비교에서 빼고 그 관리번호를 keep 의 '원본에 있음'으로 본다(되살리거나 신규로 넣지 않음).
  되돌린 뒤에는 drop 이 다시 ACTIVE(카카오 행은 HIDDEN)이므로 다음 diff 에서 평소처럼 다뤄진다.
- `rollback_car_wash_release`(월간 반영 되돌리기)는 병합을 되돌리지 않는다. 병합은 위 방법으로만.

## 파일
- 쌍 목록 CSV는 저장소에서 뺐다. 지도 서비스에서 온 상호·주소·전화가 들어 있었다. 새로 만드는 CSV도 커밋하지 않는다(`.gitignore`).
- `apply.sql` / `rollback.sql` 2026-12 에 만든 그대로 둔 파일이다. 지금 생성기는 review·favorite·report 를 `id` 와 `car_wash_id` 만 복사하므로,
  새 병합에는 이 파일을 다시 쓰지 말고 새로 만든다. 새 병합의 되돌리기는 `pipeline/README.md` 를 따른다.
