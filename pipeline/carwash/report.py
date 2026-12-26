"""[4 보고] plan → diff 리포트(md + csv)."""
from __future__ import annotations

import csv
import json
from collections import Counter, defaultdict

from .diff import CAT_CHANGED, CAT_CLOSED, CAT_ENRICH, CAT_NEW, CAT_REVIEW

CATS = (CAT_NEW, CAT_CLOSED, CAT_CHANGED, CAT_REVIEW, CAT_ENRICH)
CSV_COLUMNS = (
    "seq", "category", "op", "decision", "sido", "name", "external_id", "car_wash_id",
    "changed_fields", "before", "after", "distance_m", "reason",
)


def _short(d: dict) -> str:
    return json.dumps(d, ensure_ascii=False, sort_keys=True) if d else ""


def write_csv(plan: dict, path: str) -> None:
    # utf-8-sig: 엑셀에서 바로 열리도록
    with open(path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
        w.writeheader()
        for a in plan["actions"]:
            w.writerow({
                "seq": a["seq"], "category": a["category"], "op": a["op"], "decision": a["decision"],
                "sido": a.get("sido") or "", "name": a.get("name") or "", "external_id": a.get("external_id") or "",
                "car_wash_id": a.get("car_wash_id") or "",
                "changed_fields": ",".join(k for k in a["fields"] if k != "source_missing_months"),
                "before": _short(a.get("before") or {}), "after": _short(a["fields"]),
                "distance_m": "" if a.get("distance_m") is None else a["distance_m"], "reason": a.get("reason") or "",
            })


def _cap_notice(plan: dict) -> list[str]:
    """자동 폐업 상한을 넘은 달의 안내. 보류된 행은 다음 달에도 다시 세어지므로 저절로 풀리지 않는다."""
    n, cap = plan["stats"].get("held_cap"), plan["stats"].get("close_cap")
    if not n:
        return []
    return [
        "## 자동 폐업 상한 초과 — 사람이 승인해야 풀림",
        "",
        f"폐업 후보가 {n}곳으로 상한 {cap}곳을 넘어 전부 보류했다. 보류한 곳은 다음 달에도 다시 세어지므로,"
        " 원본에 돌아오거나 사람이 승인할 때까지 이후 폐업도 계속 보류될 수 있다.",
        "",
        "1. 원본이 덜 수집된 것은 아닌지 먼저 본다(위 원본 전체 건수를 지난달과 비교). 누락이면 승인하지 말고 다음 수집을 기다린다.",
        "2. `changes.csv` 에서 사유가 `자동 폐업` 으로 시작하는 행을 확인하고, 실제 폐업인 행의 seq 만 승인한다.",
        "",
        "```",
        f"python -m pipeline.carwash decide --plan data/carwash/releases/{plan['release']['id']}/plan.json --decision apply --seq 12,34",
        "```",
        "",
        "3. 전부 확인했다면 `--seq` 대신 `--reason-prefix \"자동 폐업\"` 으로 한 번에 승인할 수 있다.",
        "",
    ]


def render_markdown(plan: dict, *, csv_name: str = "changes.csv", pending_reports: dict | None = None,
                    title_note: str = "", examples: int = 8) -> str:
    rel, counts, stats = plan["release"], plan["counts"], plan["stats"]
    acts = plan["actions"]
    hold = sum(1 for a in acts if a["decision"] == "hold")
    missing = sum(1 for a in acts if a["op"] == "missing")
    lines = [
        f"# 세차장 데이터 월간 업데이트 — {rel['id']}",
        "",
        title_note,
        "",
        "## 요약",
        "",
        "| 구분 | 건수 | 반영 방식 |",
        "|---|---:|---|",
        f"| 신규 | {counts.get(CAT_NEW, 0)} | insert (status=ACTIVE) |",
        f"| 폐업 | {counts.get(CAT_CLOSED, 0)} | status='CLOSED' (삭제 안 함, 리뷰·즐겨찾기 보존) |",
        f"| 변경 | {counts.get(CAT_CHANGED, 0)} | 바뀐 필드만 update (보호 필드 제외) |",
        f"| 확인 필요 | {counts.get(CAT_REVIEW, 0)} | 보류 {hold}건은 반영 안 함 / 누락 기록 {missing}건은 횟수만 기록 |",
        f"| 보강(화면 영향 없음) | {counts.get(CAT_ENRICH, 0)} | 빈 메타 필드·관리번호 연결 |",
        "",
        f"- 원본 전체 {rel['source_total']:,}건 → 셀프세차장 {rel['self_total']:,}건"
        f" (원본 관리번호 중복 {rel.get('source_duplicate_ids', 0)}, 관리번호 없음 {rel.get('source_no_id', 0)})",
        f"- 기존 PUBLIC {stats.get('existing_public', 0):,}행 / 그 외 출처 {stats.get('existing_other', 0):,}행",
        f"- 매칭: 관리번호 일치 {stats.get('matched_id', 0):,} · 관리번호 변경(좌표+상호) {stats.get('matched_rekey', 0):,}"
        f" · external_id 없던 행 연결 {stats.get('matched_link', 0):,}",
        f"- 보호 필드 때문에 건너뛴 값: {stats.get('skipped_locked', 0)}"
        f" · 원본이 비어 있어 기존 값을 그대로 둔 칸: {stats.get('kept_values', 0)}",
        f"- 사라짐 판정: {rel.get('missing_gap') or '-'}"
        f" · 중복이라 폐업에서 뺀 곳 {stats.get('gone_duplicate', 0)}"
        f" · 폐업 보류(간격 {stats.get('held_gap', 0)}, 지자체 단위 누락 의심 {stats.get('held_region', 0)},"
        f" 자동 폐업 상한 초과 {stats.get('held_cap', 0)})",
        f"- 수집 경로: {rel.get('source') or '-'} ({rel.get('collected_at') or '-'})",
        f"- 전체 목록: `{csv_name}` (decision=hold 는 반영 안 됨. 반영하려면 plan.json 해당 항목 decision 을 apply 로)",
        "",
        *_cap_notice(plan),
        "## 시도별",
        "",
        "| 시도 | " + " | ".join(CATS) + " |",
        "|---|" + "---:|" * len(CATS),
    ]
    by_sido = defaultdict(Counter)
    for a in acts:
        by_sido[a.get("sido") or "(미상)"][a["category"]] += 1
    for sido in sorted(by_sido):
        lines.append(f"| {sido} | " + " | ".join(str(by_sido[sido].get(c, 0)) for c in CATS) + " |")

    reasons = Counter((a["category"], (a.get("reason") or "").split("(")[0].split(":")[0].strip()) for a in acts)
    lines += ["", "## 사유별", "", "| 구분 | 사유 | 건수 |", "|---|---|---:|"]
    for (cat, reason), n in sorted(reasons.items(), key=lambda kv: (CATS.index(kv[0][0]), -kv[1])):
        lines.append(f"| {cat} | {reason or '-'} | {n} |")

    for cat in (CAT_NEW, CAT_CLOSED, CAT_CHANGED, CAT_REVIEW):
        items = [a for a in acts if a["category"] == cat]
        if not items:
            continue
        lines += ["", f"## 예시 — {cat} ({len(items)}건 중 {min(examples, len(items))}건)", "",
                  "| # | 시도 | 상호 | 내용 | 결정 |", "|---:|---|---|---|---|"]
        for a in items[:examples]:
            detail = a.get("reason") or ""
            if cat == CAT_CHANGED:
                diffs = [f"{k}: {a['before'].get(k)!s} → {v!s}" for k, v in a["fields"].items() if k not in ("lat", "lng")]
                detail = (detail + " — " + "; ".join(diffs)) if diffs else detail
            lines.append(f"| {a['seq']} | {a.get('sido') or ''} | {a.get('name') or ''} | {detail.replace('|', '/')} | {a['decision']} |")

    if plan.get("kept"):
        names = {"phone": "전화", "road_address": "도로명", "address": "지번", "open_hours": "운영시간",
                 "car_wash_type": "유형", "name": "상호"}
        lines += ["", f"## 원본이 비어 기존 값을 그대로 둔 곳 — {len(plan['kept'])}곳", "",
                  "| 관리번호 | 칸 |", "|---|---|"]
        lines += [f"| {k['external_id']} | {', '.join(names.get(f, f) for f in k['fields'])} |" for k in plan["kept"]]

    if pending_reports is not None:
        # 공개 저장소에 올라가므로 건수만 적는다(대상·시각·내용 없음)
        lines += ["", f"## 앱 제보(PENDING) — {sum(pending_reports.values())}건", ""]
        lines += [f"- {kind}: {n}건" for kind, n in sorted(pending_reports.items())]
        lines.append("- 공개 키로 읽을 수 있는 범위의 건수다. 0건이어도 관리 화면에서 따로 확인할 것")
    lines += [
        "",
        "## 승인과 반영",
        "",
        "1. 이 PR 의 `plan.json` 이 반영 대상이다. 보류(hold) 항목을 반영하려면 해당 항목 `decision` 을 `apply` 로 고친다.",
        "2. PR 머지 → `carwash-apply` 워크플로가 Environment `carwash-apply` 승인 후 실행된다.",
        "3. 반영 직전 car_wash 전체를 `infowash.car_wash_snapshot` 에 보관하고, 한 트랜잭션으로 반영한다.",
        "4. 문제가 생기면 `carwash-rollback` 워크플로(release id 입력)로 되돌린다.",
        "",
    ]
    return "\n".join(lines)
