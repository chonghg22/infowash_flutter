"""[6 반영] / [7 롤백] — plan 검증 후 DB 함수 호출.

실제 쓰기는 DB 함수 infowash.apply_car_wash_release(plan) 가 한 트랜잭션으로 한다
(스냅숏 → insert/update/close → data_release 기록). 실패하면 아무것도 바뀌지 않는다.
"""
from __future__ import annotations

from .normalize import SYNC_FIELDS

ALLOWED_OPS = {"insert", "update", "close", "missing", "reopen", "exclude", "none"}
ALLOWED_FIELDS = set(SYNC_FIELDS) | {"external_id", "status", "source_missing_months"}


class PlanError(ValueError):
    pass


def validate_plan(plan: dict) -> list[dict]:
    """반영할 action 목록(decision=apply)만 돌려준다. 형식이 틀리면 PlanError."""
    if plan.get("version") != 1:
        raise PlanError("plan version 이 1 이 아님")
    rid = (plan.get("release") or {}).get("id")
    if not rid or not isinstance(rid, str) or len(rid) > 40:
        raise PlanError("release.id 없음/형식 오류")
    out = []
    for a in plan.get("actions") or []:
        if a.get("decision") not in ("apply", "hold"):
            raise PlanError(f"seq {a.get('seq')}: decision 은 apply/hold 만 가능")
        if a["op"] not in ALLOWED_OPS:
            raise PlanError(f"seq {a.get('seq')}: 알 수 없는 op {a['op']}")
        bad = set(a.get("fields") or {}) - ALLOWED_FIELDS
        if bad:
            raise PlanError(f"seq {a.get('seq')}: 허용되지 않은 필드 {sorted(bad)}")
        if a["decision"] != "apply" or a["op"] == "none":
            continue
        if a["op"] == "insert":
            f = a.get("fields") or {}
            if not (f.get("external_id") and f.get("name") and f.get("lat") is not None and f.get("lng") is not None):
                raise PlanError(f"seq {a['seq']}: insert 필수 값 누락")
        elif not a.get("car_wash_id"):
            raise PlanError(f"seq {a['seq']}: {a['op']} 에 car_wash_id 없음")
        if a["op"] == "close" and (a.get("fields") or {}).get("status") != "CLOSED":
            raise PlanError(f"seq {a['seq']}: close 는 status=CLOSED 여야 함")
        if a["op"] == "exclude" and (a.get("fields") or {}).get("status") != "EXCLUDED":
            raise PlanError(f"seq {a['seq']}: exclude 는 status=EXCLUDED 여야 함")
        out.append(a)
    return out


def rpc_payload(plan: dict) -> dict:
    actions = validate_plan(plan)
    return {
        "p_plan": {
            "release": plan["release"],
            "counts": plan.get("counts", {}),
            "actions": [
                {k: a.get(k) for k in ("seq", "category", "op", "car_wash_id", "external_id", "fields")}
                for a in actions
            ],
            "seen_car_wash_ids": plan.get("seen_car_wash_ids") or [],
        }
    }


def set_decisions(plan: dict, *, decision: str, reason_prefix: str | None = None, seqs: set[int] | None = None) -> int:
    """보류 항목 일괄 결정(예: '원본에 있으나 제외 규칙에 걸림: 주유소' → apply). 바꾼 건수."""
    if decision not in ("apply", "hold"):
        raise PlanError("decision 은 apply/hold")
    n = 0
    for a in plan.get("actions") or []:
        if a["op"] == "none":
            continue
        if seqs is not None and a["seq"] not in seqs:
            continue
        if reason_prefix is not None and not (a.get("reason") or "").startswith(reason_prefix):
            continue
        if a["decision"] != decision:
            a["decision"] = decision
            n += 1
    return n
