# Stranger install proof, 2026-12-12

**Status:** Partial. Local mode passes. Customer backup passes after fixes. Team mode works through
governance and a person's review, but a teammate's plugin search returns nothing until the API image
carries qmd.

**Update 2026-12-13:** the team-mode container path passes end to end from both repos' `main`
branches; see "Re-run 2026-12-13" at the end. It is not yet in a release.

**Update 2026-12-23:** re-run from the npm release (plugin 1.3.0) in four lanes; see "Re-run
2026-12-23" at the end. Team mode through `docker compose` with the bundled HTTPS proxy passes, as
does a mixed local-and-team setup. It found five more defects, all fixed; they shipped in plugin
1.3.1, and a re-run against the published 1.3.1 on 2026-12-24 passes (see the end).

This is install-kit item 7: stand up a brand-new machine from the public docs alone, keep the
receipts, and call a shape *supported* only after it passes.

## Method

- Fresh containers on the dev box: `node:22-bookworm` for clients, and the registrar's documented
  `docker compose` build for the server.
- Nothing from this box was mounted except the scratch client scripts and per-run token files (mode
  600, never printed). No `~/.teamkb`, no SOPS key, no `~/bin`.
- Public clones: registrar `c8e0203`, plugin `52982b3`, umbrella `2a1beb9`.
- Every token is redacted below. Brain content is the proof's own synthetic notes.

## Results

| Step | Source doc | Result |
|---|---|---|
| Server image build | registrar `apps/api/deploy/README.md` § Container install | Pass (110 s) |
| First token (`init --tenant acme --actor alice`) and `up -d` | same | Pass |
| Anonymous health | same § Checking it is up | Pass: `{"status":"healthy","dbConnected":true,"version":"0.8.0"}` |
| Unauthenticated search | same | Pass: `401` |
| `whoami` | same | Pass: `{"actor":"alice","role":"admin","tenants":["acme"],"tenant":"acme"}` |
| Mint a member (`token mint --actor bob`), then restart | same § Tokens | Pass |
| Team client: `brain_status`, `brain_capture` | plugin README, team mode | Pass. The capture took tenant `acme` from `whoami`; no tenant was configured on the client. |
| Team client: capture becomes searchable | — | **Failed, then fixed.** Nothing governs captures on a stranger's server, so they stayed `inbox`. Fixed by the plugin `govern` command and the registrar README section that schedules it. |
| Admin approves a member's capture | — | **Failed, then fixed.** Member captures are `untrusted`, the recommended `rec-source-trust` rule flags them, and every approval reran the policy (`422 … flagged for manual review`). Fixed by `brain-admin candidates approve`, a person's review on the server that clears flags and names them on the receipt. Proven: `approved 29f63c58… -> memory 4730fd18…`. |
| Teammate searches the approved memory | — | **Open.** The API returns it (`POST /api/search`: 1 hit), but with no qmd in the image the hit has no citation, and the plugin shows only cited hits. |
| Local mode via `npx governed-second-brain init` (npm 1.2.0) | plugin README, first install | **Fails.** `bin/init.mjs:93` has an unescaped apostrophe (`SyntaxError`). `main` is fixed; it needs a release. |
| Local mode from the public clone (`TEAMKB_TENANT_ID=acme-local`) | plugin README, other agent hosts | Pass: capture, govern (promoted 1), cited `qmd://kb-curated/…` search hit, `brain_audit_verify` ok with 1 anchor. |
| Customer backup with a real age key, local-only | umbrella runbook 006 | **Failed twice, then fixed.** First `age` was looked up only at `~/bin/age`. Then a plugin-only brain has no `brain/raw` or `brain/audit`, so the restore gate discarded every backup. After the fixes: restore gate OK, anchor re-verify passed, and a manual `age -d \| zstd -dc \| tar -x` gave `integrity_check` ok. |
| Agent-free governance pass on the server volume as uid 10001 | registrar README (new section) | Pass: processed 1, quarantined 1. |

## Fixes from this proof

| Fix | Where |
|---|---|
| `govern` command; a missing spool is an empty intake | plugin PR #123 |
| `brain-admin candidates list/approve/reject`; README governance section; qmd consequence stated | registrar PR #503 |
| Customer backup: `age` on PATH, liveness default, compiler trees only when present, runbook settings | umbrella PR #162 |

## Not exercised

- **Compile.** It needs a provider key and the Claude CLI on the stranger machine. Out of scope for a
  zero-credential container.
- **Off-host backup storage** (rsync/rclone to the customer's own host).
- **The public-certificate HTTPS path** (`compose.tls.yaml` with a real domain). Caddy holds ports
  80 and 443 on this box.
- **The bare-Linux systemd path** beyond what earlier work verified.

## Open, filed on the install-kit umbrella

1. Put qmd in the API container image, so a teammate's plugin search returns cited results. The
   registrar's staged, hash-pinned qmd runtime is the route.
2. Publish a plugin release. npm 1.2.0's installer fails, and the new `govern` command exists only on
   `main`. The owner decides release timing.

## Which shapes are supported

| Shape | Verdict |
|---|---|
| No team mode, installed from the public clone | Supported on Linux with Node 22 (this run). |
| No team mode via `npx` (npm 1.2.0) | Not supported until the next release. |
| Team mode, container install | Not on 2026-12-12 (no qmd in the image). Passes on the 2026-12-13 re-run from both repos' `main`; not yet in a release. |
| Team mode, bare Linux with qmd installed | Not proven by this run. |
| Customer backup, local-only | Supported (this run, after umbrella PR #162). |

## Re-run 2026-12-13: team mode, container install

Re-run after registrar PR #507 put an owned qmd runtime in the API image and added the API's
stale-index check.

**Method differences from 2026-12-12:**
- The server was built with `docker build -f apps/api/deploy/Dockerfile` and started with
  `docker run`, with the same hardening the image smoke uses (read-only root, `--cap-drop ALL`,
  `no-new-privileges`). It was not started through `docker compose`.
- The plugin client ran on the dev box's Node 22 with an isolated `HOME`, not inside
  `node:22-bookworm`.

**Inputs:** clean `git archive` exports of registrar `48b15aa` and plugin `6b4fc6f`. Nothing else
from this box was mounted. Tokens lived in mode-600 files and were never printed. Every command for
tokens, the govern pass and the review came from the registrar deploy README.

| Step | Result |
|---|---|
| Server start | Pass: `qmd wired — cited search enabled (… qmd 2.9.0)` and `stale-index refresh every 60s` (the image's default, not overridden) |
| `init --tenant acme --actor alice`; `token mint --actor bob --role member` | Pass |
| Plugin team mode, both users | Pass: 10 tools registered; alice and bob each `brain_capture` |
| Govern pass (README § Governing teammates' captures, container command) | Pass: processed 2, promoted 1 (alice, admin), quarantined 1 (bob, member) |
| `brain-admin candidates list`, then `approve` as alice | Pass: bob's capture listed as quarantined, member, untrusted; approved to a memory |
| Bob's plugin `brain_search` for each memory | Pass: `qmd://kb-curated/<id>.md` citations for both |

**Fixes and follow-ups from this run:**

| Item | Where |
|---|---|
| The image carries a manifest-verified qmd runtime; the stale-index check makes govern-pass and `brain-admin` promotions searchable | registrar PR #507 |
| The bare-Linux unit turns the same check on | registrar PR #509 |
| Plugin README: team governance is a scheduled server pass, not automatic | plugin PR #125 |

**Still open:** a plugin release (npm 1.2.0's installer fails, and the `govern` command exists only
on `main`; the owner decides release timing), and the bare-Linux path. Compile and off-host storage
were not exercised, for the same reasons as on 2026-12-12.

## Re-run 2026-12-23: from the release, four lanes

**Inputs:** plugin `governed-second-brain@1.3.0` from npm (tag `v1.3.0`), registrar `main`
`c1313c7` (its last release, v0.8.0, predates the container path), umbrella `main` `d01cefd`,
compiler `main` `c9a4d7e` and `intentional-cognition-os@1.23.1` from npm. Each lane ran in fresh
`node:22-bookworm` containers. Only the lane's own scratch directory was mounted. Every lane's
results were checked against its raw logs by a separate reviewer, which also scanned for secrets
(none found) and leftover containers (none left).

| Lane | Result |
|---|---|
| Team mode, `docker compose` plus `compose.tls.yaml`, on a private Docker network (Caddy's internal CA via `BRAIN_API_TLS=internal`; host ports 80/443 untouched) | **Pass.** HTTPS health `{"status":"healthy",...,"version":"0.8.0"}` (TLS 1.3, verified only with Caddy's CA), unauthenticated `401`, `whoami`, member token, two npm 1.3.0 team clients capture, server govern pass (promoted 1, quarantined 1), `brain-admin candidates approve`, and the member's `brain_search` returns `qmd://` citations for both memories. Team `brain_audit_verify`: no tamper signatures. |
| Mixed: one local-only client alongside the team | **Pass.** Its own memories are cited; team memories never appear in it, and its memories never appear in team search. |
| Local only, `npx governed-second-brain@1.3.0 init` | **Works with `--yes`.** `bin/init.mjs` runs, then capture, govern, cited search and audit verify (6 events, 2 anchors). Defects: the documented `bootstrap.cjs govern` crashes (`govern.cjs` missing from the npm package); without a terminal and without `--yes`, `init` exits 0 having built nothing; `TEAMKB_TENANT_ID` was ignored by the installer. |
| Customer backup to off-host storage: SSH (`rsync`) and an S3-compatible target (`rclone serve s3`; the MinIO image is no longer distributed) | **Works.** The archive lands on both targets with matching sha256, and a fresh host restores the off-host copy with `integrity_check` ok and a cited search. The script refuses customer mode without the customer's own key and storage. Defects: an archive that failed the restore gate was left behind; `origin-secret` and `local.json` were not backed up, so a restored brain rejected pending captures and opened as tenant `local`; the runbook's restore steps assumed our box. |
| Compile | **Partial.** ICO install, `init`, `ingest --yes`, `audit verify` and `spool emit` pass. The live model call was not made: the permission check refused passing a provider key into the container. The compile-to-govern hand-off failed: local `brain_govern` refused every compiler spool that carries a batch receipt. |

**Fixes:**

| Fix | Where |
|---|---|
| `govern.cjs` in the npm package, with a test that packs the repo and loads every entry point; local govern admits compiler spools (import batch repository); full-compile `init` reads the compiler's spool; `init` exits 1 when nothing was built; installer honours `TEAMKB_TENANT_ID` | plugin PR #137, shipping in 1.3.1 |
| Backup discards an archive that fails the gate on any exit path; archives and restores `origin-secret` and `local.json`; reports only checks that ran; runbook restore works on a plugin-only host | umbrella PR #176 (live nightly run verified 2026-12-23) |
| Deploy README: health version source, govern pass from a plugin git checkout, compose project name, internal TLS | registrar PR #522 |
| Compiler quickstart `--yes`; `ico audit verify` does not inspect spools written to the brain's directory | filed, open |

**Which shapes are supported (2026-12-23):**

| Shape | Verdict |
|---|---|
| No team mode via `npx` | Supported from plugin 1.3.1 (1.3.0 installs, but its `govern` command fails); re-proven 2026-12-24. |
| Team mode, container install with bundled HTTPS (internal CA) | Supported from registrar `main`; no registrar release contains it yet. |
| Both | Supported (same inputs as team mode). |
| Customer backup with off-host storage (SSH or S3-compatible) | Supported from umbrella `main` after PR #176. |
| Compile feeding the brain | Not yet proven: the model call was not exercised, and the hand-off fix is in plugin 1.3.1. |

**Still not exercised:** a public ACME certificate on a real domain, the bare-Linux systemd path,
and a compile with a live provider call.

## Re-run 2026-12-24: the published plugin 1.3.1

Same method: fresh containers, inputs fetched from npm and GitHub, each lane checked against its raw
logs by a separate reviewer, no secrets found, nothing left running. Inputs: `governed-second-brain@1.3.1`
(tag `v1.3.1`, SLSA provenance), registrar `main` `d6a3c27`, `intentional-cognition-os@1.23.1`.

| Lane | Result |
|---|---|
| Local only | **Pass.** Without a terminal and without `--yes`, `init` exits 1 and says to pass `--yes`. `TEAMKB_TENANT_ID=acme-local` builds that tenant. Capture, govern, cited search, audit verify (6 events, 2 anchors). `bootstrap.cjs govern` from the global npm install promotes 1, and exits 2 without the tenant variable. |
| Team mode, compose plus bundled HTTPS | **Pass.** Same as 2026-12-23, and this time the server govern pass ran from the npm 1.3.1 package (processed 2, promoted 1, quarantined 1). The capture reply now names the server's scheduled govern pass. |
| Compiler to brain hand-off (no model call) | **Pass.** A non-empty compiler spool (one candidate from a promoted report, `trustLevel low`) is admitted (`admissionRejectedFiles 0`), promoted and exported, with the batch recorded in `import_batches` and a cited `qmd://kb-curated/…` search hit. |

New findings, all minor, are filed on the install-kit epic: four compiler issues (the spool dry run
disagrees with the real emit; promoted wiki pages lack `type`, so they are skipped; the duplicate
flag counts skipped pages; `ico audit verify` does not check spools written into the brain) and
plugin message wording (qmd install hint, idle govern text, govern needing the tenant variable).

**Still not exercised:** a compile with a live provider call, a public ACME certificate on a real
domain, and the bare-Linux systemd path.

