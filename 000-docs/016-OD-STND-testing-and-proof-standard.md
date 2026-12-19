# 016 · OD · STND — Testing and proof standard

| Field | Value |
|---|---|
| **Date** | 2026-08-17 |
| **Applies to** | Bob's Big Brain umbrella, Compiler, Registrar, and plugin |
| **Status** | Canonical v1; records shipped gates and names unshipped proof work explicitly |
| **Companions** | [005 architecture](005-AT-ARCH-grounded-system-map-and-backup-scope.md), [006 backup runbook](006-AT-RNBK-brain-backup-and-restore-runbook.md), [016 development plan](016-AT-PLAN-cited-development-plan-retrieval-govern-receipts-federation.md), [017 definition of success](017-PP-OKRS-definition-of-success.md) |

## Purpose

This standard defines what evidence is required before a Bob's Big Brain change may be called
working. Green unit tests are necessary, but they are not enough for a system whose useful claim is
the composed path:

```text
source -> Compiler -> content-addressed spool -> Registrar -> qmd:// retrieval -> plugin
                                                       |
                                                       `-> audit receipt + anchor
```

Evidence stays attached to the layer that owns the behavior. Cross-repository claims require a
composed-path proof as well as each repository's local gates. A test result proves only the behavior
and boundary it exercised.

## Layer applicability

| Repository | Owned layer | Minimum change-time evidence | Additional evidence when applicable |
|---|---|---|---|
| Umbrella | Narrative, topology, runbooks, deployment helpers | forbidden-word lint for changed brand Markdown; ShellCheck for shell; system-graph sync for topology; rendered Mermaid for diagrams | live command receipt for an operational claim; restore receipt for backup changes |
| Compiler | source ingestion, deterministic kernel, model-backed compilation, spool production | lint, typecheck, tests, coverage, architecture check, CLI smoke, audit-chain positive and tamper-evidence controls | fixed-cost receipt for model work; same-input spool hash for determinism; Compiler-to-Registrar handoff for spool changes |
| Registrar | deterministic govern, durable store, retrieval, API, audit chain and anchors | validate, govern/provenance evals, retrieval ratchet, integration tests, security checks | live migration/deploy/rollback receipt; tenant negative control; anchor and truncation controls for audit changes |
| Plugin | local and team dispatch, teammate tools, independent anchor verifier | lint, scoped typecheck, unit coverage, full-chain zero-egress smoke, store-to-standalone anchor conformance | clean-install proof for packaging; tailnet probe for team mode; both local and team modes for dispatch changes |
| Composed system | Compiler -> spool -> Registrar -> plugin | one fresh happy path with a content hash, governed memory id, `qmd://` citation, and audit verification | failure-path and rollback proof at every newly crossed trust boundary |

Tests that cannot exercise their advertised dependency must fail or report an explicit skip. A green
job with the load-bearing cases silently skipped is not evidence.

## Compile deployment and wrapper tests

Run `bash scripts/test-teamkb-compile-lock.sh` for the existing Python installer
contracts and `bats scripts/test-compile-deploy.bats` for deployment and installed
wrapper branches. The shell workflow installs Bats and rsync explicitly; these
cases must run rather than silently skip a missing dependency.

The Bats fixtures use private HOME directories and a small fixture-generated Git
repository. They test full versus compile-only targets, audit-file bytes and SQLite
fixture index preservation in both deploy modes, wrapper backup, unavailable-revision
refusal, missing/malformed/drifted bundles, and exact argument/exit forwarding. A fixture installation is not a live deployment receipt.
The backup script is copied for identity checks and is never executed by this suite.

The installed umbrella wrapper validates its release manifest and the six payload
hashes recorded there before delegating to the Compiler. This checks local
manifest/payload consistency; it does not establish an independent trust anchor
against a coordinated manifest-and-payload rewrite. Mode selection, soak counting
and graduation belong to the Compiler's
`scripts/distiller/teamkb-compile-daily.sh` and `nightly-entry.py`; they require
owning-runtime branch evidence under `compile-then-govern-6ps.16`. Passing these
umbrella tests alone does not complete that broader requirement.

## Enforcement and branch protection

The table below is a dated operational snapshot, not a promise that workflow files and GitHub rules
cannot drift. Re-check the repository workflow and branch-protection API before changing this
standard.

| Repository | Checks run on pull requests | Required on `main` as of 2026-08-17 |
|---|---|---|
| Umbrella | docs honesty, system-graph sync when relevant, ShellCheck, advisory Review and Adversarial review | Branch protection is not enabled. Passing workflows and addressed review findings remain the merge policy. |
| Compiler | CI matrix, CodeQL, docs quality when relevant, mutation test for its configured paths, cross-repo nightly smoke on its own trigger | `CodeQL Analyze (javascript-typescript)`, `Test`, `Coverage`, `Lint`, `Typecheck` |
| Registrar | validate, moat evals, retrieval eval, integration, security, seam independence, docs/review workflows when relevant | `validate`, `gitleaks`, `semgrep`, `moat-evals`, `retrieval-eval`, `integration` |
| Plugin | quality, full-chain smoke, anchor conformance, advisory review | `Lint · typecheck · unit tests`, `Full-chain smoke (zero egress)`, `Anchor conformance (store ↔ standalone)` |

A check being present in a workflow does not make it required. A required check does not prove
deployment. Branch protection is a backstop; the PR evidence described in
[013-OD-STND](013-OD-STND-commit-branch-pr-conventions.md) remains mandatory.

## Harness and fixture version policy

1. Every labeled dataset, fixture, baseline, policy bundle, and machine-readable result has an
   explicit schema or dataset version. Results name that version.
2. A semantic label change creates a new dataset version. Correcting prose or adding an equivalent
   serialization does not.
3. A baseline may move only in the same PR as the behavior or fixture that justifies it. The PR
   records old value, new value, segmented results, and the decision rationale. Never lower a floor
   merely to make CI green.
4. Policy-artifact hash pins guard bytes, not meaning. Updating a pin requires reviewer-visible
   disclosure of the policy change and a fresh eval receipt.
5. Cross-repository fixtures name one owner and pin the consuming revision or released artifact.
   Consumers must not silently follow an unversioned `latest`.
6. A result from a changed harness is not directly comparable with the old result unless a bridge run
   scores the same frozen fixture through both versions.
7. Harness alignment is not yet uniform across all repositories. Until
   `compile-then-govern-6ps.17` closes, each result must report its repository, commit, command,
   dataset version, and relevant tool version rather than claiming one stack-wide harness version.

## Evaluation gates: ratchets and decisions

These are different controls and must not be described interchangeably.

**A ratchet protects shipped behavior.** It fails when a measured stratum falls below its committed
baseline minus its documented tolerance. The Registrar's synthetic retrieval check is a PR-time
ratchet over exact-term and semantic Recall@10. It guards the retrieval already shipped; it does not
prove that a new retrieval architecture should ship. A legitimate improvement raises its baseline in
the same reviewed PR.

**A decision threshold authorizes a change in behavior.** It is set before the experiment and is
evaluated on the applicable frozen set, including the existing production control arm. The live
governed-brain retrieval set is a decision surface because a cold GitHub runner cannot reproduce the
private corpus or local model. Dense, rerank, or fusion changes must beat the named control on the
predeclared strata without hiding an exact-term regression inside an aggregate.
The engineer who owns the Registrar change also owns this decision-time run and attaches its result
to that change's PR and Bead; a decision surface without a named change owner is not a release gate.

**Fail-closed safety metrics are neither averages nor tradeable.** An undocumented secret or PII
false negative fails the govern eval. Provenance-integrity cases must accept disclosed benign forks
and reject genuine edits or anchored truncation. A higher retrieval score cannot compensate for a
failed safety or provenance check.

Synthetic fixtures provide a deterministic CI floor. Live, hand-labeled queries provide the release
decision. Publish both with their scope; do not present synthetic results as team-production quality.
The review-agent three-class classifier and live golden-set gate remain unshipped work under
`compile-then-govern-6ps.13`.

## Two-tier tailnet proof

### Tier A: daily liveness, shipped

An independently scheduled VPS probe uses the published plugin in team mode against the tailnet-only
API. It requires:

- deployment evidence that identifies both the probe host and API host as Tailscale peers, and that
  the configured API address belongs to the expected peer; an address inside `100.64.0.0/10` is a
  supporting check, not identity evidence by itself;
- a pinned published-plugin release path, healthy team mode, and the reported API service version;
- a successful member-token `brain_search` in the isolated `synthetic-probe` tenant;
- no access to the team corpus and no durable write;
- a content-safe receipt and a governed alert-floor incident (delivered to Discord) on failure.

The Tier-A proof bundle combines the daily receipt with peer-identity and route or ACL evidence
captured at deployment and whenever the tailnet configuration changes. Together they prove network
reachability through the intended peers, published-package startup, and member authentication from
a machine other than the brain host. The daily address check alone does not prove tailnet
confinement. The public health endpoint alone is not an authentication proof, which is why the
isolated search is mandatory. Tier A does not prove capture, promotion, citation correctness, or
audit writing.

### Tier B: member write path, shipped

Tier B runs every Tier A check, then, through the published plugin with the member token of the
isolated `synthetic-probe` tenant, proves:

- a fresh, uniquely named capture is accepted as a proposal (`intake=created`) under a
  deterministic id, and an identical repeat collapses onto that id (`already_exists`);
- the server, asked directly, refuses a member promote, a member read of the raw inbox and a request
  naming another tenant (403), and refuses a token it never issued (401);
- the governance chain re-walk reports no tamper signatures.

"Curated search cannot find the new proposal" is asserted only where the server indexes the tenant.
The team API's search index is bound to one tenant (`intent-solutions`) and answers any other
tenant with `indexed: false` (registrar #518). On our server the check therefore cannot fail, so
the probe lists it under `unproven` in the receipt instead of counting it as a pass.

### Tier C: admin half, shipped (the scheduled default)

The canary runs Tier C by default (`TEAMKB_CANARY_TIER=c`; `b` and `a` stop earlier), and the canary
deploy runs it once as its on-deploy proof. It runs every Tier B check, then uses a second token,
`synthetic-probe-admin`: an admin of the `synthetic-probe` tenant and of nothing else, minted
2026-12-19 with a one-year expiry and stored only in the encrypted canary secrets file. The probe
refuses to make any admin write unless `whoami` shows exactly that one tenant. The plugin process
never receives this token. Tier C proves:

- a fresh member proposal is promoted through the deterministic gate (200) and the stored memory
  is active in the probe tenant;
- the promotion receipt names `synthetic-probe-admin`;
- Tier B's proposal is rejected (200) and its receipt names `synthetic-probe-admin`, so each run
  retires its own residue;
- the promoted memory is archived (200, `lifecycle=archived`) by a request whose body claims a
  different identity, and the receipt still names `synthetic-probe-admin` (registrar #517 made the
  server stamp the token's identity on lifecycle receipts);
- the chain re-walk after those admin writes reports no tamper signatures.

Each run leaves nothing active: the promoted memory is archived and Tier B's proposal is rejected.

**Still unproven by the scheduled canary**, and listed under `unproven` in every receipt: curated
search finding the promoted memory with a `qmd://` citation, and curated search excluding the
proposal and the rejected candidate. These need an indexed tenant, and our server indexes only the
company tenant; running the canary's admin writes there would put synthetic receipts and an admin
credential for the company brain on the VPS, which we do not do. A modified-receipt negative control
is covered by the registrar's audit-chain tests, not by tampering with the live chain. Until search
is proven for a probe tenant, no document may say the scheduled canary proves cited retrieval of a
newly promoted memory, and production rollout still requires a fresh manual composed-path proof of
that step.

## Tamper-evidence boundary

The local audit trail is tamper-evident. Verification establishes integrity, ordering, and rewrite
detection relative to the inputs and witnessed anchor available to the verifier. The external anchor
extends detection across a boundary the database writer does not solely control. The standalone
plugin verifier provides an implementation-independent cross-check of the anchor format.

Required positive and negative evidence for an audit change includes:

- an intact chain and anchor pass;
- an edited or reordered row fails;
- an anchored tail truncation or history deletion fails;
- a legitimate same-position fork is disclosed without being mislabeled as tamper;
- a restored backup reproduces the recorded chain and anchor checks.

The proof does **not** establish that a memory is true, that a cited memory caused an answer, that the
global receipt tip is the exact read set for a query, or that a local producer could not rewrite
history before a checkpoint was witnessed. It is not non-repudiation. Per-query read-set receipts
remain tracked in `qmd-team-intent-kb-sdg`.

## Evidence bundle and closure rule

A Bead that changes behavior closes only when its note identifies:

1. owning repository and pinned commit or release;
2. exact commands or CI run and the observed result;
3. happy path, applicable failure path, and rollback;
4. live deploy or operator receipt when the claim concerns production;
5. documented residuals as linked Beads, not prose-only promises.

If one item is unavailable because it needs another teammate, an owner decision, a daily cost reset,
or a scheduled window, keep the Bead open and name that dependency. "Implemented" and "proven in
team production" are deliberately different states.
