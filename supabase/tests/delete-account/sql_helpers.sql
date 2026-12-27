-- ── 검사 도우미(호출한 역할로 실행) ─────────────────────────────────────────
create schema t; grant usage on schema t to public;
create function t.is(what text, got text, want text) returns void language plpgsql as $$ begin
  if got is distinct from want then raise exception 'FAIL %: got % want %', what, got, want; end if;
  raise info 'ok %', what; end $$;
create function t.denied(what text, q text, state text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then perform t.is(what, sqlstate, state); return; end;
  raise exception 'FAIL %: 막히지 않음', what; end $$;
-- 되돌리면서 결과만 본다: 'rows=N' 또는 오류 코드
create function t.probe(q text) returns text language plpgsql as $$ declare n int; begin
  execute q; get diagnostics n = row_count; raise exception using errcode = 'ZZ001', message = 'rows=' || n;
exception when others then return case sqlstate when 'ZZ001' then sqlerrm else sqlstate end; end $$;
