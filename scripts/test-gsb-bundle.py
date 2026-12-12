#!/usr/bin/env python3
"""Prove `gsb bundle` on isolated git histories.

Builds a throwaway registrar repository and plugin directory, then checks that
the report is "current" when later registrar commits touch only code the plugin
does not bundle, and "behind" when one touches a bundled package — including a
package bundled only because a linked package depends on it.

Usage: python3 scripts/test-gsb-bundle.py   (exit 0 when every case behaves)
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Never let a caller's git binding (a hook exports GIT_DIR) reach the fixtures.
ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
IDENT = ["-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid"]


def git(repo: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *IDENT, *args], check=True,
                          capture_output=True, text=True, env=ENV).stdout.strip()


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def commit(repo: Path, rel: str, message: str) -> str:
    target = repo / rel
    write(target, (target.read_text() if target.exists() else "") + message + "\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
    return git(repo, "rev-parse", "HEAD")


def gsb(base: Path, *args: str, env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, str(base / "bobs-big-brain-umbrella/bin/gsb"), "bundle", *args],
                          capture_output=True, text=True, env=env or ENV)


def main() -> int:
    failures = 0

    def expect(name: str, ok: bool, detail: str = "") -> None:
        nonlocal failures
        print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n     {detail}"))
        failures += 0 if ok else 1

    base = Path(tempfile.mkdtemp(prefix="gsb-bundle-"))
    try:
        umbrella = base / "bobs-big-brain-umbrella"
        (umbrella / "bin").mkdir(parents=True)
        shutil.copy(ROOT / "bin/gsb", umbrella / "bin/gsb")
        write(umbrella / "repos.yml", f"base: {base}\nrepos:\n"
              "  - {name: bobs-big-brain-plugin, local_path: bobs-big-brain-plugin}\n"
              "  - {name: bobs-big-brain-registrar, local_path: bobs-big-brain-registrar}\n")

        registrar = base / "bobs-big-brain-registrar"
        registrar.mkdir()
        git(registrar, "init", "-q", "-b", "main")
        write(registrar / "packages/linked/package.json",
              json.dumps({"name": "@x/linked", "dependencies": {"@x/inner": "workspace:*", "left-pad": "1"}}))
        write(registrar / "packages/inner/package.json", json.dumps({"name": "@x/inner"}))
        write(registrar / "apps/unbundled/package.json", json.dumps({"name": "@x/unbundled"}))
        built_from = commit(registrar, "packages/linked/src.ts", "build point")

        plugin = base / "bobs-big-brain-plugin"
        write(plugin / "package.json", json.dumps(
            {"dependencies": {"@x/linked": "link:../bobs-big-brain-registrar/packages/linked"}}))
        write(plugin / "gsb.lock.json", json.dumps({"stack": {"govern": {"commit": built_from}}}))

        run = gsb(base, "--check")
        expect("nothing after the build point is current", run.returncode == 0 and "bundle is current" in run.stdout, run.stdout + run.stderr)
        expect("the transitive package is listed as bundled", "packages/inner" in run.stdout and "apps/unbundled" not in run.stdout, run.stdout)

        commit(registrar, "apps/unbundled/src.ts", "change outside the bundle")
        run = gsb(base, "--check")
        expect("a later commit outside bundled code is still current", run.returncode == 0 and "bundle is current" in run.stdout, run.stdout + run.stderr)

        commit(registrar, "packages/inner/src.ts", "change a transitively bundled package")
        run = gsb(base, "--check")
        expect("a later commit in a transitively bundled package is behind (--check exits 1)",
               run.returncode == 1 and "1 registrar commit(s) touch bundled code" in run.stdout
               and "change a transitively bundled package" in run.stdout, run.stdout + run.stderr)
        run = gsb(base)
        expect("without --check the same report exits 0", run.returncode == 0 and "not in the bundle" in run.stdout, run.stdout + run.stderr)

        # The dependency graph is read from git, not from whatever branch is checked out:
        # a local branch that drops the dependency must not hide the change to it.
        git(registrar, "switch", "-q", "-c", "local-work")
        write(registrar / "packages/linked/package.json", json.dumps({"name": "@x/linked"}))
        git(registrar, "add", "-A")
        git(registrar, "commit", "-q", "-m", "local branch drops the dependency")
        run = gsb(base, "--check")
        expect("a local branch that drops a dependency does not hide a change to it",
               run.returncode == 1 and "change a transitively bundled package" in run.stdout, run.stdout + run.stderr)
        git(registrar, "switch", "-q", "main")

        # A hook exports a binding to the repository it runs in; the registrar must still be the one asked.
        other = base / "other"
        other.mkdir()
        git(other, "init", "-q", "-b", "main")
        git(other, "commit", "-q", "--allow-empty", "-m", "unrelated repository")
        bound = dict(ENV, GIT_DIR=str(other / ".git"), GIT_WORK_TREE=str(other))
        run = gsb(base, "--check", env=bound)
        expect("an inherited git binding does not redirect the registrar queries",
               run.returncode == 1 and "1 registrar commit(s) touch bundled code" in run.stdout, run.stdout + run.stderr)

        # --fetch that cannot fetch is an error; the cached answer is not passed off as fresh.
        git(registrar, "remote", "add", "origin", str(base / "no-such-remote"))
        run = gsb(base, "--check", "--fetch")
        expect("a failed --fetch is an error, not a cached answer",
               run.returncode == 2 and "could not fetch the registrar" in run.stdout, run.stdout + run.stderr)
        run = gsb(base, "--check")
        expect("without --fetch the cached comparison still works", run.returncode == 1, run.stdout + run.stderr)

        # A plugin that links no registrar package has nothing to compare; that is not "every commit is missing".
        linked_manifest = (plugin / "package.json").read_text()
        write(plugin / "package.json", json.dumps({"dependencies": {"left-pad": "1"}}))
        run = gsb(base, "--check")
        expect("no linked registrar package is an error, not a list of every commit",
               run.returncode == 2 and "links no registrar package" in run.stdout, run.stdout + run.stderr)
        write(plugin / "package.json", linked_manifest)

        write(plugin / "gsb.lock.json", json.dumps({"stack": {"govern": {"commit": "0" * 40}}}))
        run = gsb(base, "--check")
        expect("an unknown build commit is an error, not 'current'", run.returncode == 2, run.stdout + run.stderr)
    finally:
        shutil.rmtree(base, ignore_errors=True)

    print("all cases passed" if failures == 0 else f"{failures} case(s) failed")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
