#!/usr/bin/env python3
"""teamkb-precheck.py — read-only policy pre-check for /teamkb-compile candidates.

Runs every candidate through all three policy layers the nightly capture path
enforces, BEFORE any `brain_capture`, so nothing burns a C8 receipt on a
candidate that was going to be refused anyway.

Layers:
  1. C8 disclosure gate  (brain-ingest-gate.sh) — takes the capture-argument
     object serialized exactly as Python's json.dumps(args, sort_keys=True,
     ensure_ascii=False), NOT the raw candidate.
  2. layer-2 classifier + secret scanner + repository-boundary filter
     (teamkb-precheck.mjs)
  3. every rule of the OPERATIVE tenant policy row (same node helper)

usage: teamkb-precheck.py <candidates.json> [--tenant <id>] [--gate <gate.sh>]
                          [--db <teamkb.db>] [--json]

Settings (flags win over the environment; there are no built-in values):
  --tenant / TEAMKB_TENANT_ID   the tenant whose policy row is checked (required)
  --gate   / TEAMKB_C8_GATE     the capture gate the nightly runs (required)
  --db     / TEAMKB_DB_PATH     default ${TEAMKB_BASE_PATH:-~/.teamkb}/teamkb.db
  BBB_REGISTRAR_ROOT            a built registrar checkout, for the node helper (required)
  BBB_NODE_BIN                  node binary, default `node`

Exit codes: 0 = no candidate would be rejected, 1 = at least one would be,
2 = harness error (missing setting, unreadable input, helper failure).
"""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import NoReturn

NODE_HELPER = Path(__file__).resolve().with_name("teamkb-precheck.mjs")


def die(message: str) -> "NoReturn":
    """A harness error: exit 2, never 1 (1 means a candidate would be rejected)."""
    print(f"teamkb-precheck: {message}", file=sys.stderr)
    raise SystemExit(2)


def default_db() -> Path:
    if os.environ.get("TEAMKB_DB_PATH"):
        return Path(os.environ["TEAMKB_DB_PATH"])
    base = os.environ.get("TEAMKB_BASE_PATH") or str(Path.home() / ".teamkb")
    return Path(base) / "teamkb.db"


def load_tenant_rules(db_path: Path, tenant_id: str) -> list[dict]:
    """The operative ruleset is the TENANT's row in governance_policies.

    The `local` tenant row is only the seeded default (2 rules) that
    seedDefaultPolicy writes for a tenant with no policy — using it makes the
    pre-check pass candidates the real pipeline would reject.
    """
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = conn.execute(
            "select rules_json from governance_policies where tenant_id = ?", (tenant_id,)
        ).fetchone()
    finally:
        conn.close()
    if row is None:
        die(f"no governance_policies row for tenant {tenant_id!r}")
    rules = json.loads(row[0])
    enabled = [r for r in rules if r.get("enabled", True)]
    if not enabled:
        die(f"tenant {tenant_id!r} policy has an empty ruleset")
    return enabled


def run_c8_gate(candidates: list[dict], gate: Path) -> tuple[int, list[str], str]:
    """Run the C8 gate over the batch exactly as c8-mcp.py wraps the args.

    c8-mcp.py builds {"text": json.dumps(arguments, sort_keys=True, ensure_ascii=False)}
    and asserts the gate echoes back that exact string. Pre-checking with any
    other shape mis-reads a pass as a fail.
    """
    if not gate.exists():
        die(f"capture gate not found: {gate}")

    lines = []
    for c in candidates:
        args = {"title": c["title"], "content": c["content"], "category": c["category"]}
        if c.get("filePaths"):
            args["filePaths"] = c["filePaths"]
        if c.get("subjects"):
            args["subjects"] = c["subjects"]
        lines.append(json.dumps({"text": json.dumps(args, sort_keys=True, ensure_ascii=False)}))

    with tempfile.TemporaryDirectory(prefix="teamkb-precheck-") as tmp:
        receipts = Path(tmp) / "c8-scratch.jsonl"
        proc = subprocess.run(
            ["bash", str(gate), "--receipts", str(receipts)],
            input="\n".join(lines) + "\n",
            text=True,
            capture_output=True,
            timeout=120,
        )
        accepted = []
        for raw in proc.stdout.splitlines():
            raw = raw.strip()
            if raw:
                try:
                    accepted.append(json.loads(raw))
                except json.JSONDecodeError:
                    pass
        return proc.returncode, accepted, proc.stderr


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("candidates")
    ap.add_argument("--tenant", default=os.environ.get("TEAMKB_TENANT_ID") or None)
    ap.add_argument("--db", type=Path, default=None)
    ap.add_argument("--gate", type=Path, default=os.environ.get("TEAMKB_C8_GATE") or None)
    ap.add_argument("--json", action="store_true", help="emit the full JSON report")
    args = ap.parse_args()
    if not args.tenant:
        die("no tenant: pass --tenant or set TEAMKB_TENANT_ID (there is no default)")
    if not args.gate:
        die("no capture gate: pass --gate or set TEAMKB_C8_GATE to the gate the nightly runs")
    if not os.environ.get("BBB_REGISTRAR_ROOT"):
        die("BBB_REGISTRAR_ROOT is not set: point it at a built registrar checkout")
    db = args.db or default_db()
    if not db.is_file():
        die(f"brain database not found: {db}")

    try:
        candidates = json.loads(Path(args.candidates).read_text())
    except (OSError, json.JSONDecodeError) as exc:
        die(f"cannot read candidates file: {exc}")
    if not isinstance(candidates, list):
        die("candidates file must contain a JSON array")

    rules = load_tenant_rules(db, args.tenant)

    with tempfile.TemporaryDirectory(prefix="teamkb-precheck-") as tmp:
        rules_path = Path(tmp) / "rules.json"
        rules_path.write_text(json.dumps(rules))
        proc = subprocess.run(
            [os.environ.get("BBB_NODE_BIN") or "node", str(NODE_HELPER), args.candidates, str(rules_path), args.tenant],
            capture_output=True,
            text=True,
            timeout=180,
        )
    if proc.returncode != 0:
        print(proc.stderr, file=sys.stderr)
        die(f"node pre-check failed rc={proc.returncode}")
    report = json.loads(proc.stdout)

    gate_rc, accepted, gate_err = run_c8_gate(candidates, args.gate)
    accepted_texts = {a.get("text") for a in accepted}

    for res, cand in zip(report["results"], candidates):
        args_obj = {"title": cand["title"], "content": cand["content"], "category": cand["category"]}
        if cand.get("filePaths"):
            args_obj["filePaths"] = cand["filePaths"]
        if cand.get("subjects"):
            args_obj["subjects"] = cand["subjects"]
        wrapped = json.dumps(args_obj, sort_keys=True, ensure_ascii=False)
        res["c8Gate"] = "accepted" if wrapped in accepted_texts else "refused"
        if res["c8Gate"] == "refused":
            res["blocking"].append("c8-gate: refused")
            res["verdict"] = "REJECT"

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        for res in report["results"]:
            print(f"[{res['verdict']:6s}] {res['title']}")
            for b in res["blocking"]:
                print(f"         BLOCK  {b}")
            for f in res["flagged"]:
                print(f"         flag   {f}")
            for e in res["errored"]:
                print(f"         ERROR  {e}")
        counts: dict[str, int] = {}
        for res in report["results"]:
            counts[res["verdict"]] = counts.get(res["verdict"], 0) + 1
        print()
        print(f"candidates={len(candidates)}  rules={len(rules)}  gate_rc={gate_rc}  " + "  ".join(f"{k}={v}" for k, v in sorted(counts.items())))
        if gate_err.strip():
            print(f"gate stderr: {gate_err.strip()[:400]}", file=sys.stderr)

    rejected = [r for r in report["results"] if r["verdict"] == "REJECT"]
    return 1 if rejected else 0


if __name__ == "__main__":
    sys.exit(main())
