<!-- fetched by CI — DO NOT HAND-EDIT. Source of truth: the repo's own CHANGELOG.md. -->
<!-- source: https://raw.githubusercontent.com/intent-solutions-io/bobs-big-brain-umbrella/main/CHANGELOG.md -->
<!-- fetched-at: 2026-12-26T07:13:12Z -->

# Changelog

All notable changes to the **Bob's Big Brain** umbrella are documented here.
This is the umbrella / landing repo (the thesis, the competitive teardown, and the
map to the plugin + engines) — application code and its own changelogs live in the
engine and plugin repos. Format based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed

- `bin/teamkb-backup.sh` now archives `revoked-actors.json`, the team API's list of removed people,
  and the restore gate requires it back byte-identical. Without it, restoring an archive whose
  `tokens.json` still held a removed person's token gave that person access again. Runbook 006 adds
  the check to make before restarting a team server from an older archive.
- `bin/teamkb-backup.sh`: `tokens.json`, `origin-secret` and `local.json` are staged as
  regular copies (`cp -L`), and the cleanup never shreds through a symlink, so a symlinked secret
  is archived as its content and its live target is never wiped. A run whose archive name already
  exists (two runs in one second) now refuses instead of adopting and later deleting the earlier
  archive. Runbook 006 restores into a fresh `mktemp` directory, so leftovers from an interrupted
  restore cannot be copied in.
- `bin/teamkb-backup.sh`: a restore-gate decrypt or extract failure (for example a
  `SOPS_AGE_KEY_FILE` that does not match a recipient) now takes the normal failure path: the
  archive is deleted, the reason (`decrypt_failed` / `extract_failed`) is alerted, and the run exits
  non-zero. Before, `set -e` ended the run first and left an archive that never passed the gate. A
  missing or unreadable identity file now stops the run before the brain is read, and the EXIT trap
  deletes any archive that did not reach the end of the gate, whatever stopped the run.
- The backup now captures the plugin local mode's `origin-secret` (per-install HMAC key, inside the
  age-encrypted archive like `tokens.json`) and `local.json` (recorded tenant) when present, and the
  restore gate requires them back byte-identical. Without them a restored brain rejected the
  captures pending in `spool/` and opened as tenant `local`.
- The success line and the MANIFEST `components` list name only what ran and what was archived: an
  absent compile DB, `tokens.json`, `origin-secret` or `local.json` is reported as absent, and a
  skipped or inconclusive anchor re-verify is no longer reported as re-verified.
- Runbook 006's restore procedure runs on a customer host with only the plugin: `age` from `PATH`,
  `integrity_check` only on databases present in the archive (with a warning that `sqlite3` creates
  an empty database on a missing path and prints `ok`), writer stop/start steps for hosts without
  our systemd user unit, compiler trees copied only when present, and `origin-secret` plus
  `local.json` restored. Found by the 2026-12-23 stranger-install proof.
- The restore gate judges `tokens.json`, `origin-secret` and `local.json` against the staged copy,
  not the live tree, so a plugin capture that creates `origin-secret` mid-run no longer fails a good
  backup. A restored file that differs is reported as `*_mismatch`, not `*_missing`, and a host
  without `cmp` is refused up front. Staged `tokens.json` and `origin-secret` are shredded at exit,
  and the script header and runbook no longer claim plaintext never touches durable disk (staging
  is under `TMPDIR`); the runbook restores through `/dev/shm` and covers a custom `TEAMKB_HOME`,
  `TEAMKB_ORIGIN_SECRET` and `TEAMKB_TENANT_ID`. 005-AT-ARCH and CLAUDE.md list the new Tier-A
  files.

### Changed

- The pre-push check is now [affectest](https://github.com/jeremylongshore/affectest) v0.1.2
  reading `.affectest.json`, replacing `scripts/check-changed.sh` and its rule test. Same
  behaviour: a change under `.beads/` alone runs nothing, anything else runs every check the
  workflows run, and a pass is recorded against the exact working tree. The shellcheck helper
  moved to `scripts/lint-shell.sh`. `.affectest.json` is pinned in `.harness-hash` in place of the
  old script. The hook block sits at the top of `.beads/hooks/pre-push`; CLAUDE.md and AGENTS.md
  carry affectest's Essential commands block.
- The test-selection companion is renamed from its working name `code-intel` to `affectest`
  (repo `jeremylongshore/affectest`, local `~/000-projects/affectest/`) in `repos.yml`,
  `system-graph.yml`, the topology map and CLAUDE.md, ahead of its first release.
- The tailnet canary runs tier C by default: after tier B it uses a probe-tenant-only admin token
  to promote a fresh proposal (stored active, receipt names the probe admin), reject tier B's
  proposal (so each run retires its residue), and archive the promoted memory under a receipt that
  names the token even though the request claims another identity; the chain re-walk follows. The
  probe refuses admin writes unless the token is scoped to exactly the probe tenant, and never hands
  it to the plugin. Curated-search assertions run only where the server indexes the tenant; on our
  server they are listed under `unproven` in the receipt instead of passing vacuously (they could
  not fail, because the API indexes only the company tenant). The canary deploys plugin 1.3.0 and
  its unit timeout is 300 s. Doc 016 says exactly what is and is not proven.
- The tailnet canary runs tier B by default: after the tier A checks it proves the member write path
  from the VPS through the published plugin (capture accepted as a proposal, idempotent repeat, not in
  curated search, server refuses member promote, raw-inbox read, another tenant and an unknown token,
  audit chain clean). The canary deploy now runs it once and fails on a failed proof. The admin half of
  tier B is still open (`000-docs/016`).

- Align the vendored audit-harness with published v2.0.0, preserving the existing
  shell wrapper and all six policy pins. Record 63 installer payload identities
  plus the pinned SemVer document needed by the migration links. Upstream tool
  claims remain separate from Brain policy; this source update does not deploy
  runtime scripts or adopt unpublished 3.0.0 behavior.

### Fixed

- **The review skill says hold decisions belong to a person.** `/teamkb-review` now lists
  `brain_holds` and `brain_hold_recommend`, drops blanket shell access for `echo`-only phase
  markers, and tells the agent to recommend on a hold and never resolve one by another route
  (curator CLI, `sqlite3`, scripts). The agent had resolved six holds through the curator
  CLI, which records its caller as a human. It also explains the policy-flagged candidates
  that now reach the review queue.

- **The R2 backup copy is now verified instead of assumed.** rclone v1.60 reads each upload back by
  version ID, which Cloudflare R2 rejects (501 NotImplemented), so every nightly R2 push failed its
  first attempt and the retry skipped the already-uploaded file without checking it. The backup now
  uploads with `--s3-no-head` and compares the remote MD5 with the local archive (byte count where a
  remote reports no MD5); a mismatch alerts like any failed off-host push.

- **Preserve separately managed quality observers:** full compiler deployment now
  seeds the public quality-digest bootstrap only when its destination is absent.
  Existing files, modes and symlinks are retained, and the helper reports whether
  it seeded or preserved the path. Publication of a complete seed cannot replace
  a concurrently created destination. The two new fixture regressions failed
  against the old helper; deterministic publication-boundary competition and
  seed/publication failure controls also pass. Fresh bootstrap and compile-only
  behavior remain covered. Validation at source `a642db4`: [18 Bats and 13 installer
  cases passed in hosted CI](https://github.com/intent-solutions-io/bobs-big-brain-umbrella/actions/runs/40428535512).
  Source repair only; no installed script or schedule is changed by this commit.
  Bead: `compile-then-govern-jgh`.

- **Nightly recovery verified (2026-09-13):** reviewed compiler bundles restored the five
  September 8–12 target dates: 15 proposals, 14 promotions, refreshed indexes, and independent
  audit receipts with zero tamper signatures or anchor breaks. All 14 published memories
  were retrieved from the tenant index. Repeating all five dates performed no model calls,
  sends, or methodology writes; the default dispatcher reports zero pending dates. The final
  bundle bounds each date at 3,000 seconds plus a 10-second termination grace and reaps nested
  orphaned processes. Source/deployment details, exact rollback, tests, and the unobserved next
  scheduled night are recorded in the [scheduling runbook](https://github.com/intent-solutions-io/bobs-big-brain-umbrella/blob/main/.claude/skills/teamkb-compile/references/scheduling.md).

- **Nightly compiler deployment drift:** the installed entry verifies a commit-addressed, hash-verified compiler
  bundle read from reviewed Git objects, preserving the compiler's provider, C8, outcome and
  lock safeguards when umbrella scripts are redeployed. `--compile-only` leaves backup/quality
  runtimes untouched; prior bundles and the previous entry remain available for rollback.
  The methodology audit log is preserved, and fixture tests cover stale checkouts, unreviewed
  revisions, incomplete bundles, runtime drift, idempotence and rollback.

- **Mermaid verification guidance:** local `mmdc` rendering through Playwright Chromium is now
  documented and backed by a committed no-sandbox Puppeteer config; GitHub remains the visual
  parity check, not the only available validation path.
- **Eval reproducibility backup gap:** `eval-anchor/` and `corpus-machine/` are now Tier B in the
  restore-tested, encrypted brain archive, with manifest counts and fail-closed restore checks.
- **TeamKB backup failure path now uses governed Buzz** (`spine-8fl.3.13`): the canonical
  `bin/teamkb-backup.sh` preserves quiesced full-brain snapshots, staged Tier-A/B archiving,
  dual-recipient encryption, restore/anchor verification, and off-host retention while routing
  failures and degraded off-host outcomes through Intent OS `af_dispatch` on `sys-backups` with
  MiniMax-M3 normalization requested. Owner-neutral liveness is restore-gated; lock skips record
  an explicit marker without advancing `.ok`. The change is source-only until the reviewed deploy,
  canary, and rollback receipt exists.

### Added

- **Stack-wide testing and proof standard** (`016-OD-STND`): records which evidence applies to each
  repository, distinguishes workflow presence from branch-protection enforcement, defines harness
  and fixture versioning plus ratchet-vs-decision eval policy, separates shipped Tier-A tailnet
  liveness from the pending state-changing Tier-B canary, and documents the exact limits of audit proof.
- **Tier-A synthetic-teammate canary**: the VPS now runs the published team-mode plugin against the
  live tailnet-only brain every day with a dedicated member token. The probe fails closed outside
  `100.64.0.0/10`, checks `brain_status`, requires a successful search in an isolated synthetic
  tenant to prove member-token authentication without exposing team data, writes content-safe
  receipts, and routes failures through the Intent OS alert floor to Buzz `sys-incidents`.
- **Advisory MiniMax-M3 PR reviewer** for this docs/brand-surface repo, plus
  `REVIEW.md` (the reviewer law tailored for a docs repo). Two independent lanes:
  an honesty/accuracy lane and a claims-audit lane that catches forbidden-word
  synonyms and version-table drift the mechanical `docs-honesty` regex lint
  cannot. Advisory only — never a required check; the blocking gate stays the
  honesty lint + markdownlint + link check. (#57)

### Changed

- **Engine repos renamed to carry the product brand** (2026-07-19): the compile
  engine `jeremylongshore/intentional-cognition-os` is now
  **`jeremylongshore/bobs-big-brain-compiler`** (public name: Bob's Big Brain
  Compiler) and the govern engine `jeremylongshore/qmd-team-intent-kb` is now
  **`jeremylongshore/bobs-big-brain-registrar`** (public name: Bob's Big Brain
  Registrar). GitHub 301-redirects the old URLs. Deliberately **unchanged**: the
  npm package `intentional-cognition-os`, the `@qmd-team-intent-kb/*` and
  `@ico/*` npm scopes, the GHCR image name, and bead prefixes — artifact
  identifiers keep their history. The ICO/INTKB acronyms are retired on public
  surfaces; `repos.yml`, the aggregation script, the README engine table,
  diagrams, and the living topology docs (`005-AT-ARCH`, `007-AT-SMAP`) now use
  Compiler/Registrar. Stale changelog mirrors under the old filenames were
  deleted (they don't self-clean).
- **Private plugin marketplace retired from the topology + system map**: the
  redirect-only private repo `intent-solutions-io/team-intent-claude-plugins`
  was archived (2026-07-17), so `repos.yml` (now 4 repos, dropped the dead
  `marketplace` layer), `CLAUDE.md`, `005-AT-ARCH`, and `007-AT-SMAP` were
  corrected to a single public-plugin distribution channel with local + team
  runtime modes ("team" is a mode of the public plugin, not a separate build). (#58)
- **README accuracy pass** against current flagship state: ICO v1.14.0 →
  v1.21.0, plugin v1.1.1 → v1.1.2, INTKB "8 packages" → "9 packages"; the
  retrieval description now states the delivered serving path is deterministic
  and LLM-free — qmd BM25 fused with a native in-process FTS5 backend via
  reciprocal-rank fusion (RRF, k=60) + freshness/category reranking, replacing
  the "BM25 + vector + LLM reranking" framing that implied the brain serves
  qmd's hybrid+model path. Thesis, honesty box, and structure preserved. (#59)

## [2026-07-16] — Bob's Big Brain rename, contributor surface & changelog automation

### Added

- `AGENTS.md` — a concise, repo-specific contributor guide (scope boundary,
  working-surface commands, trust-model language, Beads workflow), replacing the
  duplicated generic boilerplate; rode with CLAUDE.md currency fixes (product
  name, repo map, team-mode write tools, honesty-lint documentation). (#52)
- **Push-based changelog aggregation**: all four sub-repos now send a
  `changelog-updated` `repository_dispatch` to this repo when a merged PR touches
  their `CHANGELOG.md`, so `changelogs/` refreshes within minutes instead of
  waiting for the weekly cron. Sender workflows: ICO #155, INTKB #250, plugin
  #46, team marketplace #5; the receiver shipped earlier as #29.
- "Powered by [tobi/qmd](https://github.com/tobi/qmd)" credit and the `bbb-qmd`
  operator tip in the README. (#50)
- `.greptile` review config for the umbrella. (#38)

### Changed

- **Public product name renamed to "Bob's Big Brain"** across the README, banner,
  and social card. (#37)
- **Repos renamed to match the product**: `governed-second-brain` →
  `bobs-big-brain-umbrella` (#49) and the plugin repo →
  `bobs-big-brain-plugin` (references canonicalized in #46, local dir matched in
  #48). Old GitHub URLs auto-redirect; local dirs now equal remote names.

## [2026-07-13] — Capture pipeline & proof tracks

### Added

- **Agent-reviewed capture inbox**: decision record `014-AT-DECR`, the nightly
  review agent, and the digest. (#39)
- Team auto-capture buy-in + rollout runbook `015-AT-RNBK`. (#40)
- The backup now re-verifies the restored external anchor against the restored
  chain (not just presence). (#43)

### Changed

- Honesty lint: bare "append-only" / "ordered log" claims fail the gate unless qualified (by protocol / hash-chained / disclosed same-timestamp forks) or negated. (#44)
- The three drifted teamkb runtime scripts deduped to one source of truth. (#42)

### Fixed

- `teamkb-backup` records the `.ok` success marker again, restoring the
  two-marker liveness doctrine. (#45)

## [2026-06-30] — Working surface, honesty gates & nightly compile

### Added

- **The umbrella as the single working surface**: topology map `007-AT-SMAP`,
  the `bin/gsb` cross-repo helper over `repos.yml`, and self-updating live
  stats in `005-AT-ARCH` §0. (#14)
- Pull-based cross-repo CHANGELOG aggregation (`changelogs/` mirror +
  `scripts/aggregate-changelogs.sh` + the weekly workflow). (#29)
- Nightly `teamkb-compile` job that compiles the day's work into the governed
  brain (#25) and a govern-quality drift canary for the nightly loop (#34).
- **Forbidden-words honesty doc-lint + CI gate**
  (`scripts/lint-forbidden-words.sh`, per ISEDC decision D1). (#33)
- Wiki-Memory category competitive teardown + canon review + ISEDC decision
  record (#28); e06 adopt-list gap analysis + risk assessment `010-AT-RISK` (#30).
- Grounded system map `005-AT-ARCH` + full-brain backup/DR runbook
  `006-AT-RNBK` (#12); the external anchor log captured in backup Tier A with
  restore gated on it (#31).
- EPIC 1 decision record + govern-at-merge system map (#10);
  Dolt-as-substrate + distributed-remote exploration (#7).

### Changed

- Clarified in the docs: the local↔team bridge is the **single remote brain**
  (ratified D27); Cloudflare R2 is off-host **backup only**, not the bridge. (#13)

### Fixed

- All `~/.teamkb` writers serialized under one flock, closing the concurrent-
  writer corruption window. (#32)

## [2026-06-18] — Scaffolding & the retrieval decision

### Added

- `CODE_OF_CONDUCT.md` (Contributor Covenant 2.1) and this `CHANGELOG.md`. (#4)
- Retrieval-backend decision recorded in repo guidance: ship BM25-on-qmd now →
  eval-gate a lean native sqlite-vec path on EmbeddingGemma-300M; skip qmd's heavy
  hybrid; pin the model weights. Canonical ADR in INTKB `038-AT-DECR`, tracked in
  epic `qmd-team-intent-kb-0t9`. (#2)

### Changed

- Status table: the installable plugin pinned to **v0.1.6** (#3); ICO **v1.14.0**;
  the plugin row added (npm + SLSA provenance); `qmd-team-intent-kb` pinned to
  **v0.7.0** (was v0.6.0). (#6)
- CLAUDE.md trust-model guidance: the external chain-head anchor described as
  **implemented** (verifiable via `ico audit verify`) rather than "on the
  roadmap". (#5, #6)

## [2026-06-16] — Productization

### Added

- Full product landing README — competitive teardown, dual-theme Mermaid diagrams
  (sequence + architecture), the receipts/audit thesis, and getting-started.
- Dark/light SVG banner (editable `<text>`), 2× PNG renders (2400×680), and a
  1280×640 social card.
- `CLAUDE.md` repo guidance — thesis framing, audit-honesty rules, editing
  conventions.

### Changed

- Repo renamed `intent-solutions-io/compile-then-govern` →
  `intent-solutions-io/governed-second-brain` (renamed again to
  `bobs-big-brain-umbrella` on 2026-07-14 — see above; all old URLs
  auto-redirect).
- Audit trail framed as **tamper-evident** (detection), never tamper-proof; the
  external chain-head anchor is implemented and verifiable via `ico audit verify`.

## [2026-06-01] — Genesis

### Added

- Initial *Compile-Then-Govern* ecosystem landing: the "compile, then govern"
  thesis, the dependency map (ICO · INTKB · qmd), and governance files
  (`CONTRIBUTING.md`, `SECURITY.md`, `LICENSE`).
