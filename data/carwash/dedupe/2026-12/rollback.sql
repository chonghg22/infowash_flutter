-- 중복 정리 dedupe-2026-12-tier1 되돌리기: 이 batch 의 병합을 나중 것부터 unmerge_car_wash 로 하나씩 되돌린다.
-- 리뷰·즐겨찾기·제보는 원래 세차장으로, drop 은 ACTIVE·kakao_id 복원, keep 은 병합이 채운 칸만 원래 값으로.
-- 병합 뒤 그 행들이 다시 병합·삭제됐으면 실패하고 아무것도 바뀌지 않는다 → README 의 '백업 테이블로 복원' 참고.
begin;
do $$
declare r record; n int := 0;
begin
  for r in select drop_id from infowash.car_wash_merge_log
           where batch = 'dedupe-2026-12-tier1' and unmerged_at is null order by id desc loop
    perform infowash.unmerge_car_wash(r.drop_id);
    n := n + 1;
  end loop;
  raise notice 'unmerged %', n;
end $$;
select count(*) as still_merged from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1' and unmerged_at is null;
commit;
