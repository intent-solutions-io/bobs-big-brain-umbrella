<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
    <img alt="Bob's Big Brain — local-first, citation-backed knowledge with receipts. Compile, then govern." src="assets/banner-light.svg" width="860">
  </picture>
</p>

<h1 align="center">Bob's Big Brain</h1>

<p align="center">
  <strong>The governed team brain — cited recall, hash-chained receipts.</strong><br>
  Turn <em>your own</em> files into a governed, <code>qmd://</code>-cited team brain with a tamper-evident audit trail — for humans and agents.<br>
  <strong>Compile, then govern.</strong> Local by default; remote sharing is your opt-in.
</p>

<p align="center">
  <a href="https://github.com/jeremylongshore/bobs-big-brain-compiler/actions/workflows/ci.yml"><img src="https://github.com/jeremylongshore/bobs-big-brain-compiler/actions/workflows/ci.yml/badge.svg" alt="Compiler CI"></a>
  <a href="https://github.com/jeremylongshore/bobs-big-brain-registrar/actions/workflows/ci.yml"><img src="https://github.com/jeremylongshore/bobs-big-brain-registrar/actions/workflows/ci.yml/badge.svg" alt="Registrar CI"></a>
  <a href="https://www.npmjs.com/package/intentional-cognition-os"><img src="https://img.shields.io/npm/v/intentional-cognition-os?style=flat-square&logo=npm&label=compiler" alt="the compiler on npm"></a>
<a href="https://ko-fi.com/U5S225PTME"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="ko-fi"></a>
  <img src="https://img.shields.io/badge/License-Apache--2.0-10b981?style=flat-square" alt="License: Apache-2.0">
  <img src="https://img.shields.io/badge/local--first-on--device-0ea5e9?style=flat-square" alt="local-first">
</p>

<p align="center">
  <strong>▸ Get the plugin:</strong>
  <a href="https://github.com/jeremylongshore/bobs-big-brain-plugin"><strong>bobs-big-brain-plugin</strong></a>
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <strong>Engines:</strong>
  <a href="https://github.com/jeremylongshore/bobs-big-brain-compiler">bobs-big-brain-compiler</a> ·
  <a href="https://github.com/jeremylongshore/bobs-big-brain-registrar">bobs-big-brain-registrar</a>
</p>

---

This repo is the umbrella for the **Bob's Big Brain** stack: local-first team knowledge built on a *compile, then govern* architecture. Each component is its own repository with its own CI and releases. This repo explains what they are, how they fit together and why the design works the way it does. No application code lives here.

## The 60-second version

Most "AI memory" tools focus on recall. Bob's Big Brain adds the two things a team needs before it can trust what an agent remembers:

- **Compile.** Raw sources become derived knowledge: summaries, concepts, topic pages, links, contradictions and gaps, each traced to its source.
- **Govern.** Every proposed memory passes a deterministic pipeline (dedupe, secret and PII checks, policy, trust levels) before it becomes searchable team memory. Governance decisions are written to a SHA-256 hash-chained audit log.

Search returns a `qmd://` citation to the governed memory file behind each hit, which records its author, trust level and content hash. It runs on your machine, stores everything in SQLite and Markdown you can read, and needs no hosted service.

## The problem

Agents remember more every month. When something goes wrong, the question is no longer "did it remember?" but "where did that knowledge come from, who let it in, and can you show me?"

Recall can't answer that. A team needs a record: what was admitted, by which rule, from which source, and a way to check later that the record hasn't been quietly edited. That record is what this stack is built around.

## How we're different

Other tools compete on recall. We compete on **governance and receipts**.

| Capability | How it works |
|---|---|
| Derived knowledge | The Compiler CLI runs six passes over your sources with the model provider you configure. Optional; the plugin works without it. |
| Deterministic governance | Code, not a model, decides what is admitted: dedupe, secret and PII scan, policy rules, trust levels, then promote, quarantine or hold for review. |
| Cited retrieval | Every search hit carries a `qmd://<collection>/<path>` URI pointing at the governed source file. |
| Tamper-evident history | Governance decisions are hash-chained, and chain-head snapshots are kept so a later rewrite of the history can be detected. |
| Local and team modes | One plugin. Local mode runs in-process on your machine; team mode connects to a shared brain on your own server with per-user tokens. |

## What's in the stack

| Repo | Layer | What it does |
|------|-------|--------------|
| **[bobs-big-brain-compiler](https://github.com/jeremylongshore/bobs-big-brain-compiler)** | **Compile** | Reads and organizes raw sources (npm: `intentional-cognition-os`). Ingests PDF, Markdown, HTML and plain text, compiles it into semantic knowledge through six passes, runs research tasks, and emits a governance spool. Deterministic kernel (SQLite + JSONL) plus an LLM compiler. 5 workspace packages, Apache-2.0. |
| **[bobs-big-brain-registrar](https://github.com/jeremylongshore/bobs-big-brain-registrar)** | **Govern** | Decides what's admitted to team memory, by code, and keeps the audit record. Consumes the Compiler's spool, runs every candidate through dedupe → policy → promotion, keeps a hash-chained audit log (append-only by protocol), and exports curated memory to a searchable Markdown tree. Also ships the team API server. 6 apps + 10 packages, Apache-2.0. |
| **[qmd](https://github.com/tobi/qmd)** (`@tobilu/qmd`) | **Retrieve** | On-device search for Markdown, by [@tobi](https://github.com/tobi). qmd supplies the BM25 arm; the Registrar fuses it with native SQLite FTS5 and a local EmbeddingGemma vector arm through reciprocal-rank fusion (k=60), then reranks for freshness and category. No LLM call at query time. Every hit is a `qmd://<collection>/<path>` citation. |
| **[bobs-big-brain-plugin](https://github.com/jeremylongshore/bobs-big-brain-plugin)** | **Package** | The thing you install. One stdio MCP server that bundles the Registrar libraries: capture, govern, search and audit-verify in local mode, or a token-authenticated client for a team server. Supported in Claude Code; packaged for Codex, Grok Build, Hermes and other MCP hosts (see the plugin README for each host's test status). |

**Powered by [tobi/qmd](https://github.com/tobi/qmd).** We pin `@tobilu/qmd` to an exact version and upgrade it in one step across the Registrar, the plugin bundle and running installs. A weekly check flags a newer upstream release, and every upgrade must pass the search canary, integration tests and retrieval evals. We don't fork it: Bob's Big Brain is the compile, govern, receipts and packaging layer around it.

**Operator tip:** bare `qmd` uses your personal `~/.cache/qmd`. The team index lives under `~/.teamkb/qmd-index/<tenant>/`. From a [registrar](https://github.com/jeremylongshore/bobs-big-brain-registrar) checkout, `./scripts/bbb-qmd status` shows the pinned binary and team index, and `pnpm search-canary` checks search health. Full runbook: [042-OD-OPSM](https://github.com/jeremylongshore/bobs-big-brain-registrar/blob/main/000-docs/042-OD-OPSM-bbb-qmd-operator-runbook.md).

**How the repos fit together.** The engines and qmd form the compile → govern → retrieve pipeline; the plugin bundles the governance libraries and can call the Compiler CLI; this umbrella maps them all.

```mermaid
%%{init: {'theme':'base','themeVariables':{
  'primaryColor':'#0ea5e9','primaryBorderColor':'#0284c7','primaryTextColor':'#ffffff',
  'lineColor':'#38bdf8','clusterBkg':'#0c192910','clusterBorder':'#0ea5e9'}}}%%
flowchart TB
    UMB["<b>bobs-big-brain-umbrella</b><br/>the map (you are here)"]
    subgraph ENG["Engines"]
        ICO["<b>bobs-big-brain-compiler</b><br/>compile"]
        INTKB["<b>bobs-big-brain-registrar</b><br/>govern"]
    end
    QMD["<b>qmd</b> (by @tobi)<br/>retrieve · upstream, pinned"]
    PLUG["<b>bobs-big-brain-plugin</b><br/>the installable product"]

    UMB -. documents .-> ICO
    UMB -. documents .-> INTKB
    UMB -. documents .-> PLUG
    PLUG -. optional CLI .-> ICO
    PLUG -->|bundles| INTKB
    ICO -->|spool| INTKB
    INTKB -->|curated tree| QMD
    QMD -->|qmd:// citations| PLUG
```

## How it works

A source becomes governed memory and then a cited search result:

```mermaid
sequenceDiagram
    participant S as Raw source
    participant ICO as Compiler — compile
    participant SP as Spool (JSONL contract)
    participant KB as Registrar — govern
    participant Q as qmd — retrieve
    participant A as Agent / Human

    S->>ICO: ingest
    ICO->>ICO: 6 passes — sources→concepts→topics→links→contradictions→gaps
    ICO->>SP: emit candidate (tenant-scoped, SHA-256 manifest)
    SP->>KB: intake
    KB->>KB: dedupe → policy → promote (deterministic)
    KB->>Q: export curated tree + index
    A->>Q: query
    Q-->>A: search hits + qmd:// citations
    Note over ICO,KB: Compiler JSONL traces and Registrar SQLite governance receipts are separate
```

**Five steps:** ingest → **compile** (derive, don't dump) → spool (the tenant-scoped JSONL hand-off between repos) → **govern** (dedupe, policy, promote, all by code) → **retrieve** (cited, on-device). The Compiler and the Registrar each keep their own hash-chained record, each with its own verifier.

## Architecture

```mermaid
%%{init: {'theme':'base','themeVariables':{
  'primaryColor':'#0ea5e9','primaryBorderColor':'#0284c7','primaryTextColor':'#ffffff',
  'lineColor':'#38bdf8','clusterBkg':'#0c192910','clusterBorder':'#0ea5e9'}}}%%
flowchart TB
    subgraph SRC["Raw corpus"]
        D["PDF · Markdown · HTML · text"]
    end
    subgraph ICO["bobs-big-brain-compiler (Compile)"]
        K["Kernel — SQLite + JSONL<br/>state · provenance · audit"]
        C["Compiler — LLM<br/>6 passes · ask · research"]
    end
    subgraph KB["bobs-big-brain-registrar (Govern)"]
        CUR["Curator — dedupe → policy → promote"]
        AUD["Hash-chained append-only audit + git-exporter"]
        MCP["MCP server / REST"]
    end
    subgraph QMD["qmd (Retrieve)"]
        IDX["Fused retrieval<br/>qmd BM25 + native FTS5 + dense sqlite-vec"]
    end
    D --> C --> K
    K -->|spool emit| CUR
    CUR --> AUD --> IDX
    IDX --> MCP --> Out["Agents + Humans<br/>answers with qmd:// citations"]
```

**The rule that makes it work:** *the model proposes; deterministic code owns durable state.* Compilation, synthesis and contradiction detection are probabilistic and live in the compiler. Storage, governance, permissions, audit and promotion are deterministic and live in the kernel and the Registrar. A model can suggest a memory; only code can admit it.

## The two flagships, up close

### The Compiler — reads and organizes

[`bobs-big-brain-compiler`](https://github.com/jeremylongshore/bobs-big-brain-compiler) (npm: `intentional-cognition-os`) is a local-first knowledge OS with a CLI (`ico`). It **derives** rather than indexes: six passes compute source summaries, concepts, topic pages, backlinks, contradictions and gaps, with raw and derived content kept strictly apart and provenance recorded from the first byte. Hard questions get a research workspace run by five agents (collector, summarizer, skeptic, integrator, orchestrator), archived when done. When knowledge is ready to share, the Compiler **emits a spool**, the tenant-scoped JSONL contract the Registrar consumes.

### The Registrar — the governance layer

[`bobs-big-brain-registrar`](https://github.com/jeremylongshore/bobs-big-brain-registrar) is the deterministic control plane for team memory. Every candidate, from the Compiler's spool or a direct capture, runs through **dedupe → policy → promotion**: secret and PII detection, trust levels and tenant isolation, all enforced in code. Promotions, rejections and transitions go into a **hash-chained audit log, append-only by protocol**. Curated memory is exported to a category-routed Markdown tree and indexed for search. The Registrar also ships the team API server (container image or systemd), an admin CLI for tokens and review, and an MCP server whose search defaults to curated memory.

### qmd — the retrieval substrate

[`qmd`](https://github.com/tobi/qmd) (by [@tobi](https://github.com/tobi)) is on-device Markdown search with no API key. In our serving path it supplies the BM25 arm; the Registrar adds in-process SQLite FTS5 and an EmbeddingGemma-300M vector arm (sqlite-vec), fuses all three with reciprocal-rank fusion (k=60), then reranks for freshness and category. If the embedder isn't available, search keeps working on the two keyword arms. Every result is a `qmd://<collection>/<path>` URI, which is the citation an answer needs.

## Citations, traces and governance receipts

Three artifacts carry the record through the pipeline.

**1. The spool candidate** — the Compiler's hand-off. Tenant-scoped, schema-versioned, size-capped, with a SHA-256 manifest. Abbreviated example:

```json
{
  "schemaVersion": "1",
  "id": "c639f0ca-47a8-51df-af06-736f03cbffc4",
  "status": "inbox",
  "source": "import",
  "title": "Transformer attention mechanism",
  "category": "architecture",
  "tenantId": "acme-team",
  "metadata": { "filePaths": ["wiki/topics/transformers.md"], "tags": ["transformer"] },
  "prePolicyFlags": { "potentialSecret": false, "lowConfidence": false, "duplicateSuspect": false },
  "capturedAt": "2026-06-01T00:00:00.000Z"
}
```

**2. The Compiler trace** — each `ico ask` appends an event to the Compiler's hash-chained JSONL trace, recording how many of the answer's citations verified against the corpus. Abbreviated example:

```jsonc
{ "event_type": "ask", "correlation_id": "…",
  "payload": { "verifiedCitations": 1, "unverifiedCitations": 0 },
  "prev_hash": "9f2c…" }
```

**3. Verification** — each chain has its own verifier. `ico audit verify` walks the Compiler's JSONL trace:

```console
$ ico audit verify --json
{ "ok": true, "filesScanned": 1, "totalEvents": 61, "cleanFiles": 1, "breaks": [] }
```

`brain_audit_verify` (a plugin tool) walks the Registrar's governance chain in SQLite and checks it against the retained chain-head snapshots. Run both when you want both sides checked.

### What the receipt does *not* do — read this before you trust it

The audit trail is **tamper-evident, not tamper-proof**:

| Surface | What it gives you | Its limit |
|---|---|---|
| Local governance chain | Detects a past decision that was edited or moved. | Someone with write access could rewrite the whole chain and re-hash it. |
| Chain-head snapshots + git witness | Earlier snapshots expose that kind of full rewrite. The plugin commits each snapshot to a local git repo. | Someone who can rewrite the store, the snapshots and the git witness together can still evade these local checks. Push the witness off the machine for independent evidence. |
| Team server | Per-user tokens; `brain_audit_verify` reports the server's re-walk of its chain. | It records which token acted, not a cryptographic signature from that person. |

A citation shows where a fact came from, not that a model used it correctly. No immutable-storage or blockchain claim is made.

## Is it real? — the proof

- **Clean-machine install proof.** On 2026-12-12 a fresh container followed only the public docs and passed local mode from a clone. On 2026-12-13 team mode passed with the server in a fresh, hardened container and the plugin clients on a separate Node 22 install with an isolated home directory: governance pass, admin approval and a cited teammate search. Both runs used `main`. The record, including what broke first and how it was fixed, is [000-docs/043](000-docs/043-AA-AUDR-stranger-install-proof-2026-12-12.md).
- **Retrieval is measured.** Every Registrar pull request runs a retrieval ratchet over a committed synthetic corpus and fails if recall drops. On our own server, a nightly eval runs 42 hand-labeled queries against a frozen snapshot of the real brain and fails below a committed floor.
- **Governance is measured.** A required CI job scores the govern checks for precision and recall and fails on any missed secret or PII.
- **End-to-end smoke every night.** A key-free CI job replays govern → retrieve → cite off a frozen fixture, with no API calls and no secrets. The [2026-06-14 demo run](https://github.com/jeremylongshore/bobs-big-brain-compiler/blob/9dc7488/dogfood/runs/demo-2026-06-14T031420Z/summary.json) records all seven stages, compile included.
- **Dog-food trail.** The Compiler's citation-verify rate on real corpora is [published](https://github.com/jeremylongshore/bobs-big-brain-compiler/blob/main/dogfood/progress.md) (latest entry 2026-05-22); the source content stays private.

## Getting started

**Most people want the plugin**: governed capture and cited search inside Claude Code, with compilation optional.

→ **[jeremylongshore/bobs-big-brain-plugin](https://github.com/jeremylongshore/bobs-big-brain-plugin)**. In Claude Code: `claude plugin marketplace add jeremylongshore/bobs-big-brain-plugin`, then `claude plugin install governed-second-brain`. The plugin README covers other hosts and the `init` command that builds a brain from a folder.

> **Known issue:** the published npm installer (`npx governed-second-brain init`, v1.2.0) exits with a syntax error. It's fixed on `main` and ships with the next release. Until then, use the marketplace install above, or run the bundled server from a clone as described in the plugin README's other-hosts section.

**Running a shared team brain** on your own server — container image or systemd, admin tokens, optional HTTPS, scheduled governance and a search-quality check — is covered in the Registrar's [deploy guide](https://github.com/jeremylongshore/bobs-big-brain-registrar/blob/main/apps/api/deploy/README.md). It lives on `main` and is newer than the latest Registrar release (v0.8.0).

<!-- intent-select-partner:start -->
[![Intent Solutions: Claude Partner Network Select Services Partner](https://raw.githubusercontent.com/intent-solutions-io/.github/b82af5d3e7951d85e39ea9e65cc24ee8278722a7/assets/brand/claude-select-partner.svg)](https://intentsolutions.io/)

Intent Solutions is a Claude Partner Network Select Services Partner.
<!-- intent-select-partner:end -->

**Run the pipeline from source.** This replays govern → retrieve → cite off a fixture with no model calls. You need Node 22+, git, jq and Corepack:

```bash
corepack enable

# 1. clone both engines
git clone https://github.com/jeremylongshore/bobs-big-brain-compiler.git
git clone https://github.com/jeremylongshore/bobs-big-brain-registrar.git

# 2. build the Registrar (installs the pinned qmd binary)
cd bobs-big-brain-registrar && pnpm install --frozen-lockfile && pnpm build && cd ..

# 3. run the deterministic half of the chain off a fixture (govern → retrieve → cite)
cd bobs-big-brain-compiler
pnpm install --frozen-lockfile
pnpm build
export PATH="$PWD/../bobs-big-brain-registrar/node_modules/.bin:$PATH"
scripts/demo-e2e.sh --intkb-repo ../bobs-big-brain-registrar \
  --from-spool dogfood/fixtures/smoke-spool
```

For the full demo, compile included, configure a model provider in the Compiler first (your source text is sent to that provider), then run the same command without `--from-spool`; keep `--intkb-repo`.

## Release tags and source state

Latest GitHub releases as of 2026-12-13. `main` in the plugin and Registrar is ahead of these tags: the team-server kit, the plugin's `govern` command and the installer fix are merged but not yet released.

| Repo | Version | License |
|------|---------|---------|
| [bobs-big-brain-plugin](https://github.com/jeremylongshore/bobs-big-brain-plugin) (the installable product) | [v1.2.0](https://github.com/jeremylongshore/bobs-big-brain-plugin/releases/tag/v1.2.0) | Apache-2.0 |
| [bobs-big-brain-compiler](https://github.com/jeremylongshore/bobs-big-brain-compiler) (npm: `intentional-cognition-os`) | [v1.23.1](https://github.com/jeremylongshore/bobs-big-brain-compiler/releases/tag/v1.23.1) | Apache-2.0 |
| [bobs-big-brain-registrar](https://github.com/jeremylongshore/bobs-big-brain-registrar) | v0.8.0 | Apache-2.0 |
| [qmd](https://github.com/tobi/qmd) (upstream dependency) | 2.9.0 on `main`, exact pin (the v0.8.0 release pins 2.5.3) | MIT |

## Documentation

- **Ecosystem thesis** — *"Compile, Then Govern"*, grounded in Semantic Scholar sources and reviewed through an AI-assisted academic review workflow. Copies live in both flagships at `000-docs/034-AT-NTRP-ecosystem-thesis.md`; they have drifted apart, so read them as design history and take current behavior from the code.
- **Build-direction decision record** — `000-docs/035-AT-DECR-post-thesis-build-direction-2026-05-23.md` (both repos).
- Each repo's `000-docs/` holds its architecture, standards and ADRs.

## License

Apache-2.0 covers the code in both flagships, the plugin and this umbrella. Embedding model weights carry their own upstream terms. qmd is MIT-licensed by its author, [@tobi](https://github.com/tobi). See each repo's `LICENSE`.

---

<p align="center">
  Intent Solutions — <a href="https://intentsolutions.io">intentsolutions.io</a>
</p>
