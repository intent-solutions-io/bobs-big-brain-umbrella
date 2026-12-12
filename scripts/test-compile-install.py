#!/usr/bin/env python3
"""Hermetic ownership/rollback tests with Git objects and real installed entries."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("installer", ROOT / "bin/install-teamkb-compiler.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class InstallTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="compiler-install-")
        self.root = Path(self.temp.name)
        self.source = self.root / "compiler"
        self.source.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.payload = self.source / "scripts/distiller"
        self.payload.mkdir(parents=True)
        for name in installer.FILES:
            text = "#!/bin/sh\nexit 0\n" if name.endswith(".sh") else "# fixture\n" if name.endswith(".py") else "// fixture\n"
            (self.payload / name).write_text(text)
        (self.payload / "nightly-entry.py").write_text("print('fixture-compiler-ran')\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture reviewed compiler")
        self.revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", self.revision)
        self.destination = self.root / "home/.local/lib/teamkb-compile"

    def tearDown(self):
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.source), *args], check=True, capture_output=True, text=True).stdout

    def run_entry(self):
        env = os.environ.copy()
        env["HOME"] = str(self.root / "home")
        env.pop("TEAMKB_COMPILE_RELEASE", None)
        return subprocess.run(["bash", str(ROOT / "bin/teamkb-compile-daily.sh")], env=env,
                              capture_output=True, text=True, timeout=10)

    def test_git_objects_ignore_changed_checkout_and_deploy_idempotently(self):
        (self.payload / "nightly-entry.py").write_text("raise SystemExit('wrong checkout')\n")
        receipt = installer.install(self.source, self.destination, self.revision)
        self.assertEqual(receipt["revision"], self.revision)
        result = self.run_entry()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "fixture-compiler-ran")
        installer.install(self.source, self.destination, self.revision)
        self.assertEqual((self.destination / "current").resolve().name, self.revision)

    def test_unreviewed_revision_refused_without_replacing_current(self):
        installer.install(self.source, self.destination, self.revision)
        (self.payload / "nightly-entry.py").write_text("print('unreviewed')\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture unreviewed compiler")
        with self.assertRaises(subprocess.CalledProcessError):
            installer.install(self.source, self.destination, self.git("rev-parse", "HEAD").strip())
        self.assertEqual((self.destination / "current").resolve().name, self.revision)

    def test_mutable_ref_is_refused_even_when_local_main_exists(self):
        for revision in ("refs/remotes/origin/main", "main", self.revision[:12], ""):
            with self.subTest(revision=revision), self.assertRaises(ValueError):
                installer.install(self.source, self.destination, revision)
        self.assertFalse((self.destination / "current").exists())

    def test_deploy_requires_explicit_revision_before_any_install(self):
        env = os.environ.copy()
        env.update(HOME=str(self.root / "empty-home"), TEAMKB_COMPILER_REPO=str(self.source))
        env.pop("TEAMKB_COMPILER_REVISION", None)
        result = subprocess.run(["bash", str(ROOT / "bin/deploy-teamkb-compile.sh"), "--compile-only"],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 64)
        self.assertIn("full reviewed compiler commit SHA", result.stderr)
        self.assertFalse((self.root / "empty-home").exists())

    def test_missing_file_refused_without_activation(self):
        (self.payload / "c8-mcp.py").unlink()
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture incomplete compiler")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        with self.assertRaises(subprocess.CalledProcessError):
            installer.install(self.source, self.destination, revision)
        self.assertFalse((self.destination / "current").exists())

    def test_notification_helper_is_pinned_and_missing_or_drifted_helper_refuses(self):
        # This entry models the actual Compiler's sibling-source dependency.
        (self.payload / "notify-routing.sh").write_text("notify_routing_load() { :; }\n")
        (self.payload / "nightly-entry.py").write_text(
            "import pathlib,subprocess\n"
            "root=pathlib.Path(__file__).resolve().parent\n"
            "raise SystemExit(subprocess.call(['bash', str(root/'teamkb-compile-daily.sh')]))\n")
        (self.payload / "teamkb-compile-daily.sh").write_text(
            '#!/bin/bash\nset -eu\n. "$(dirname "$0")/notify-routing.sh"\n'
            'notify_routing_load\nprintf "fixture-dependency-ran\\n"\n')
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture sibling-source dependency")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        receipt = installer.install(self.source, self.destination, revision)
        release = self.destination / "current"
        manifest = json.loads((release / "manifest.json").read_text())
        self.assertIn("notify-routing.sh", manifest["sha256"])
        self.assertEqual(receipt["files"], 6)
        result = self.run_entry()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "fixture-dependency-ran")
        helper = release / "notify-routing.sh"
        original = helper.read_bytes()
        for content in (None, b'echo unverified-helper-executed\n'):
            with self.subTest(content=content):
                if content is None:
                    helper.unlink()
                else:
                    helper.write_bytes(content)
                result = self.run_entry()
                self.assertEqual(result.returncode, 69, result.stdout + result.stderr)
                self.assertNotIn("unverified-helper-executed", result.stdout)
                self.assertEqual(result.stdout, "")
        helper.write_bytes(original)

    def test_missing_notification_helper_does_not_replace_current(self):
        installer.install(self.source, self.destination, self.revision)
        helper = self.payload / "notify-routing.sh"
        helper.unlink(missing_ok=True)
        # Ensure a new revision even before the installer includes this helper.
        (self.payload / "nightly-entry.py").write_text("print('incomplete-upgrade')\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture missing notification helper")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        with self.assertRaises(subprocess.CalledProcessError):
            installer.install(self.source, self.destination, revision)
        self.assertEqual((self.destination / "current").resolve().name, self.revision)
        self.assertEqual(self.run_entry().stdout.strip(), "fixture-compiler-ran")

    def metrics_revision(self, include_helper=True):
        (self.payload / 'teamkb-compile-daily.sh').write_text(
            '#!/bin/sh\npython3 "$(dirname "$0")/review-metrics.py"\n')
        (self.payload / 'nightly-entry.py').write_text(
            "import pathlib,subprocess\n"
            "root=pathlib.Path(__file__).resolve().parent\n"
            "raise SystemExit(subprocess.call(['bash',str(root/'teamkb-compile-daily.sh')]))\n")
        if include_helper:
            (self.payload / 'review-metrics.py').write_text("print('fixture-metrics-helper-ran')\n")
        self.git('add', '.')
        self.git('commit', '-qm', 'Fixture metrics bundle')
        revision = self.git('rev-parse', 'HEAD').strip()
        self.git('update-ref', 'refs/remotes/origin/main', revision)
        return revision

    def test_metrics_helper_is_copied_from_commit_and_verified_before_execution(self):
        revision = self.metrics_revision()
        (self.payload / 'review-metrics.py').write_text("print('wrong-checkout-helper')\n")
        receipt = installer.install(self.source, self.destination, revision)
        self.assertEqual(receipt['files'], 7)
        release = self.destination / 'current'
        manifest = json.loads((release / 'manifest.json').read_text())
        self.assertIn('review-metrics.py', manifest['sha256'])
        self.assertEqual(self.run_entry().stdout.strip(), 'fixture-metrics-helper-ran')
        helper = release / 'review-metrics.py'
        original = helper.read_bytes()
        for payload in (None, b"print('unverified-metrics-helper')\n"):
            with self.subTest(payload=payload):
                if payload is None:
                    helper.unlink()
                else:
                    helper.write_bytes(payload)
                result = self.run_entry()
                self.assertEqual(result.returncode, 69)
                self.assertEqual(result.stdout, '')
        helper.write_bytes(original)
        # A six-file manifest produced by an old installer cannot silently omit
        # the dependency declared by the hash-verified newer wrapper.
        del manifest['sha256']['review-metrics.py']
        (release / 'manifest.json').write_text(json.dumps(manifest))
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertEqual(result.stdout, '')

    def test_missing_metrics_source_does_not_replace_current_legacy_bundle(self):
        installer.install(self.source, self.destination, self.revision)
        revision = self.metrics_revision(include_helper=False)
        with self.assertRaises(ValueError):
            installer.install(self.source, self.destination, revision)
        self.assertEqual((self.destination / 'current').resolve().name, self.revision)
        self.assertEqual(self.run_entry().stdout.strip(), 'fixture-compiler-ran')

    def test_metrics_upgrade_and_legacy_rollback_are_both_verified(self):
        installer.install(self.source, self.destination, self.revision)
        revision = self.metrics_revision()
        installer.install(self.source, self.destination, revision)
        self.assertEqual(self.run_entry().stdout.strip(), 'fixture-metrics-helper-ran')
        self.assertEqual((self.destination / 'previous').resolve().name, self.revision)
        rollback = self.destination / 'rollback-metrics-link'
        rollback.symlink_to((self.destination / 'previous').resolve())
        os.replace(rollback, self.destination / 'current')
        self.assertEqual(self.run_entry().stdout.strip(), 'fixture-compiler-ran')
        installer.install(self.source, self.destination, self.revision)
        self.assertEqual(self.run_entry().returncode, 0)

    def test_installer_and_wrapper_agree_on_optional_helpers(self):
        import ast, re
        wrapper = (ROOT / "bin/teamkb-compile-daily.sh").read_text()
        match = re.search(r"^\s*optional = (\{[^}]*\})$", wrapper, re.M)
        self.assertIsNotNone(match, "wrapper no longer declares its optional helper set")
        self.assertEqual(ast.literal_eval(match.group(1)), set(installer.OPTIONAL_HELPERS))

    def gate_revision(self, include=("default-capture-gate.sh", "default-capture-preflight.sh")):
        (self.payload / "teamkb-compile-daily.sh").write_text(
            '#!/bin/sh\n# defaults: default-capture-gate.sh default-capture-preflight.sh\nexit 0\n')
        for name in include:
            (self.payload / name).write_text("#!/bin/sh\nexit 0\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture bundled capture gate")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        return revision

    def test_bundled_gate_helpers_are_pinned_and_verified(self):
        revision = self.gate_revision()
        receipt = installer.install(self.source, self.destination, revision)
        self.assertEqual(receipt["files"], 8)
        release = self.destination / "current"
        manifest = json.loads((release / "manifest.json").read_text())
        for name in ("default-capture-gate.sh", "default-capture-preflight.sh"):
            self.assertIn(name, manifest["sha256"])
            self.assertEqual(os.stat(release / name).st_mode & 0o777, 0o755)
        self.assertEqual(self.run_entry().stdout.strip(), "fixture-compiler-ran")
        gate = release / "default-capture-gate.sh"
        gate.write_text("#!/bin/sh\necho unverified\n")
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertEqual(result.stdout, "")

    def test_compile_script_naming_a_missing_gate_helper_is_refused(self):
        installer.install(self.source, self.destination, self.revision)
        for missing in ("default-capture-gate.sh", "default-capture-preflight.sh"):
            with self.subTest(missing=missing):
                kept = tuple(n for n in ("default-capture-gate.sh", "default-capture-preflight.sh") if n != missing)
                for name in ("default-capture-gate.sh", "default-capture-preflight.sh"):
                    (self.payload / name).unlink(missing_ok=True)
                revision = self.gate_revision(include=kept)
                with self.assertRaisesRegex(ValueError, missing):
                    installer.install(self.source, self.destination, revision)
                self.assertEqual((self.destination / "current").resolve().name, self.revision)
                self.assertEqual(self.run_entry().stdout.strip(), "fixture-compiler-ran")

    def test_installed_bundle_with_an_unpinned_named_gate_helper_is_refused(self):
        revision = self.gate_revision()
        installer.install(self.source, self.destination, revision)
        manifest_path = self.destination / "current/manifest.json"
        manifest = json.loads(manifest_path.read_text())
        del manifest["sha256"]["default-capture-preflight.sh"]
        manifest_path.write_text(json.dumps(manifest))
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertEqual(result.stdout, "")

    def test_unknown_extra_file_in_manifest_is_refused(self):
        installer.install(self.source, self.destination, self.revision)
        manifest_path = self.destination / "current/manifest.json"
        manifest = json.loads(manifest_path.read_text())
        manifest["sha256"]["surprise.sh"] = "0" * 64
        manifest_path.write_text(json.dumps(manifest))
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertEqual(result.stdout, "")

    def test_legacy_five_file_manifest_is_refused(self):
        installer.install(self.source, self.destination, self.revision)
        manifest = self.destination / "current/manifest.json"
        data = json.loads(manifest.read_text())
        del data["sha256"]["notify-routing.sh"]
        manifest.write_text(json.dumps(data))
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertEqual(result.stdout, "")
        # Do not overwrite a previously installed release under the same SHA.
        with self.assertRaises(ValueError):
            installer.install(self.source, self.destination, self.revision)
        self.assertEqual((self.destination / "current").resolve().name, self.revision)

    def test_invalid_notification_helper_does_not_replace_current(self):
        installer.install(self.source, self.destination, self.revision)
        (self.payload / "notify-routing.sh").write_text("if then broken shell\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture invalid notification helper")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        with self.assertRaises(subprocess.CalledProcessError):
            installer.install(self.source, self.destination, revision)
        self.assertEqual((self.destination / "current").resolve().name, self.revision)
        self.assertEqual(self.run_entry().stdout.strip(), "fixture-compiler-ran")

    def test_runtime_drift_is_refused_before_compiler_exec(self):
        installer.install(self.source, self.destination, self.revision)
        (self.destination / "current/nightly-entry.py").write_text("print('untrusted')\n")
        result = self.run_entry()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("untrusted", result.stdout)
        with self.assertRaises(ValueError):
            installer.install(self.source, self.destination, self.revision)

    def test_malformed_manifest_returns_sanitized_unavailable_status(self):
        installer.install(self.source, self.destination, self.revision)
        manifest = self.destination / "current/manifest.json"
        data = json.loads(manifest.read_text())
        data["sha256"] = list(installer.FILES)
        manifest.write_text(json.dumps(data))
        result = self.run_entry()
        self.assertEqual(result.returncode, 69)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_upgrade_retains_previous_bundle_for_rollback(self):
        installer.install(self.source, self.destination, self.revision)
        (self.payload / "nightly-entry.py").write_text("print('second-compiler')\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Fixture reviewed upgrade")
        revision = self.git("rev-parse", "HEAD").strip()
        self.git("update-ref", "refs/remotes/origin/main", revision)
        installer.install(self.source, self.destination, revision)
        self.assertEqual((self.destination / "previous").resolve().name, self.revision)
        rollback = self.destination / "rollback-link"
        rollback.symlink_to((self.destination / "previous").resolve())
        os.replace(rollback, self.destination / "current")
        self.assertEqual(self.run_entry().stdout.strip(), "fixture-compiler-ran")

    def test_compile_only_deploy_preserves_audit_and_unrelated_runtimes(self):
        home = self.root / "home"
        audit = home / ".claude/skills/teamkb-compile/methodology/decisions.jsonl"
        audit.parent.mkdir(parents=True)
        audit.write_text('{"date":"fixture-preserved"}\n')
        (home / "bin").mkdir()
        for name in ("teamkb-backup.sh", "teamkb-quality-digest.sh"):
            (home / "bin" / name).write_text("existing runtime fixture\n")
        env = os.environ.copy()
        env.update(HOME=str(home), TEAMKB_COMPILER_REPO=str(self.source), TEAMKB_COMPILER_REVISION=self.revision)
        result = subprocess.run(["bash", str(ROOT / "bin/deploy-teamkb-compile.sh"), "--compile-only"],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(audit.read_text(), '{"date":"fixture-preserved"}\n')
        for name in ("teamkb-backup.sh", "teamkb-quality-digest.sh"):
            self.assertEqual((home / "bin" / name).read_text(), "existing runtime fixture\n")
        result = subprocess.run(["bash", str(home / "bin/teamkb-compile-daily.sh")], env=env,
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "fixture-compiler-ran")


if __name__ == "__main__":
    unittest.main()
