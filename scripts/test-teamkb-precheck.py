#!/usr/bin/env python3
"""Tests for the compile skill's read-only candidate pre-check.

The pre-check runs a batch of proposed captures through the tenant's policy
rules (a node helper loading a BUILT registrar) and the capture gate the nightly
uses, before anything is captured. These tests stand up a stand-in registrar
build, a stand-in gate and a scratch brain database, so they need node and
python3 only, no registrar build and no live brain.

What they pin:
  * no built-in tenant, gate or registrar path: each missing setting is a
    harness error (exit 2), never "rejected" (exit 1) or a silent pass;
  * a candidate the gate refuses, or a policy rule fails, is REJECT (exit 1);
  * clean candidates PASS (exit 0);
  * the gate receives each candidate exactly as the capture proxy wraps it.
"""

from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PRECHECK = ROOT / ".claude/skills/teamkb-compile/scripts/teamkb-precheck.py"

# Stand-in registrar modules: the same export names the helper imports.
CLASSIFIER = "export function classifyContent(t) { return { piiFindings: [], secretFindings: [] }; }\n"
SCANNER = "export function scanForSecrets(t) { return t.includes('SECRET-TOKEN') ? [{ id: 'stub' }] : []; }\n"
DISCLOSURE = "export function scanForDisclosure() { return null; }\nexport function assertDisclosureClean() {}\n"
POLICY = textwrap.dedent("""\
    const pass = () => ({ outcome: 'pass', reason: 'ok' });
    export const evaluateSecretDetection = pass;
    export const evaluateTenantMatch = pass;
    export const evaluateSourceTrust = pass;
    export const evaluateRelevanceScore = pass;
    export const evaluateSensitivityGate = pass;
    export const evaluateDedupCheck = pass;
    export const evaluateContentSanitization = pass;
    export function evaluateContentLength(c, rule) {
      return c.content.length >= rule.parameters.minLength
        ? { outcome: 'pass', reason: 'long enough' }
        : { outcome: 'fail', reason: 'too short' };
    }
""")

# Stand-in gate: echoes each line back (a pass) unless the wrapped text says REFUSE-ME;
# records exactly what it was given.
GATE = textwrap.dedent("""\
    #!/bin/sh
    [ "$1" = --receipts ] || exit 64
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> "$GATE_SEEN"
      case "$line" in *REFUSE-ME*) ;; *) printf '%s\\n' "$line" ;; esac
    done
    exit 0
""")


class PrecheckTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        reg = self.root / "registrar"
        for rel, body in {
            "packages/claude-runtime/dist/secrets/content-classifier.js": CLASSIFIER,
            "packages/claude-runtime/dist/secrets/secret-scanner.js": SCANNER,
            "packages/common/dist/disclosure-filter.js": DISCLOSURE,
            "packages/policy-engine/dist/index.js": POLICY,
        }.items():
            path = reg / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body)
        self.gate = self.root / "gate.sh"
        self.gate.write_text(GATE)
        self.gate.chmod(0o755)
        self.db = self.root / "teamkb.db"
        conn = sqlite3.connect(self.db)
        conn.execute("create table governance_policies (tenant_id text, rules_json text)")
        rules = [{"id": "len", "type": "content_length", "enabled": True, "parameters": {"minLength": 20}}]
        conn.execute("insert into governance_policies values (?, ?)", ("acme", json.dumps(rules)))
        conn.commit()
        conn.close()
        self.seen = self.root / "gate-seen.txt"
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.root),
            "BBB_REGISTRAR_ROOT": str(reg),
            "TEAMKB_TENANT_ID": "acme",
            "TEAMKB_C8_GATE": str(self.gate),
            "TEAMKB_DB_PATH": str(self.db),
            "GATE_SEEN": str(self.seen),
        }

    def tearDown(self):
        self.tmp.cleanup()

    def run_precheck(self, candidates, env=None, extra=()):
        path = self.root / "candidates.json"
        path.write_text(json.dumps(candidates))
        return subprocess.run(
            ["python3", str(PRECHECK), str(path), *extra],
            env=env if env is not None else self.env,
            capture_output=True, text=True, timeout=120,
        )

    def clean(self, title="A clean convention"):
        return {"title": title, "content": "Keep each task on its own branch and pull request.",
                "category": "convention"}

    def test_clean_candidates_pass(self):
        result = self.run_precheck([self.clean(), self.clean("Another")])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS=2", result.stdout)

    def test_a_policy_failure_is_a_rejection(self):
        result = self.run_precheck([{"title": "Short", "content": "tiny", "category": "reference"}])
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("len: too short", result.stdout)

    def test_a_secret_finding_is_a_rejection(self):
        candidate = self.clean()
        candidate["content"] += " SECRET-TOKEN"
        result = self.run_precheck([candidate])
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("secret-scanner: 1 finding", result.stdout)

    def test_a_gate_refusal_is_a_rejection_and_the_gate_gets_the_proxy_wrapping(self):
        refused = self.clean("REFUSE-ME please")
        result = self.run_precheck([self.clean(), refused])
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("[REJECT] REFUSE-ME please", result.stdout)
        self.assertIn("c8-gate: refused", result.stdout)
        lines = self.seen.read_text().splitlines()
        self.assertEqual(len(lines), 2)
        wrapped = json.loads(lines[1])["text"]
        self.assertEqual(wrapped, json.dumps({"title": refused["title"], "content": refused["content"],
                                              "category": refused["category"]},
                                             sort_keys=True, ensure_ascii=False))

    def test_flags_win_over_the_environment(self):
        env = dict(self.env, TEAMKB_TENANT_ID="nobody")
        result = self.run_precheck([self.clean()], env=env, extra=("--tenant", "acme"))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_each_missing_setting_is_a_harness_error_not_a_rejection(self):
        cases = {
            "TEAMKB_TENANT_ID": "no tenant",
            "TEAMKB_C8_GATE": "no capture gate",
            "BBB_REGISTRAR_ROOT": "BBB_REGISTRAR_ROOT is not set",
        }
        for name, message in cases.items():
            with self.subTest(missing=name):
                env = {k: v for k, v in self.env.items() if k != name}
                result = self.run_precheck([self.clean()], env=env)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn(message, result.stderr)
        self.assertFalse(self.seen.exists(), "the gate must not run when a setting is missing")

    def test_other_harness_failures_exit_2(self):
        with self.subTest("unknown tenant"):
            env = dict(self.env, TEAMKB_TENANT_ID="other")
            result = self.run_precheck([self.clean()], env=env)
            self.assertEqual(result.returncode, 2)
            self.assertIn("no governance_policies row for tenant 'other'", result.stderr)
        with self.subTest("missing database"):
            env = dict(self.env, TEAMKB_DB_PATH=str(self.root / "absent.db"))
            self.assertEqual(self.run_precheck([self.clean()], env=env).returncode, 2)
        with self.subTest("candidates not a list"):
            self.assertEqual(self.run_precheck({"title": "x"}).returncode, 2)
        with self.subTest("registrar not built"):
            env = dict(self.env, BBB_REGISTRAR_ROOT=str(self.root / "empty"))
            self.assertEqual(self.run_precheck([self.clean()], env=env).returncode, 2)


if __name__ == "__main__":
    unittest.main()
