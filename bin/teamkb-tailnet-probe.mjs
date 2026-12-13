#!/usr/bin/env node
// teamkb-tailnet-probe.mjs — the SYNTHETIC TEAMMATE (bead compile-then-govern-6ps,
// Track 1). Proves a teammate is really connected to the governed brain over the
// tailnet WITHOUT bothering a real teammate: it drives the EXACT installed plugin
// runtime (governed-brain.cjs, team mode) — the same artifact a teammate's Claude
// Code loads — over MCP stdio, using a dedicated `synthetic-probe` MEMBER token,
// from a genuinely separate tailnet node (the VPS) against the live brain.
//
// It is NOT a per-PR CI test — GH runners aren't on the tailnet. It's a scheduled
// LIVENESS canary. Two tiers:
//   --tier a  (default) — one call: brain_status. Answers "is a teammate really
//                         connected, from tailscale?" cheaply, every morning.
//   --tier b  — everything in tier A, then the member write path: a unique capture
//               is accepted as a PROPOSAL, a repeat is idempotent, curated search
//               cannot see it, the SERVER refuses a member promote and a member
//               raw-inbox read (403) and a request naming another tenant (403), an
//               unknown token is refused (401) and the governance chain reports no
//               tamper signatures. Writes one inbox candidate per run, only in the token's
//               isolated synthetic-probe tenant (6ps.4).
//
// HONESTY CONDITION (Kleppmann): this must run from a DIFFERENT tailnet node than
// the brain host, over a REAL per-user token. The anti-loopback guard fails closed
// if TEAMKB_API_URL is loopback — a probe that talks to localhost proves nothing
// about the tailnet.
//
// Zero dependencies (Node built-ins only) so it runs anywhere node is, incl. a bare
// VPS. Exit 0 = all assertions passed; exit 1 = a failure (the wrapper dispatches through the governed Intent OS alert floor, which delivers to Discord).

import { spawn } from 'node:child_process';
import process from 'node:process';

// ── args ─────────────────────────────────────────────────────────────────────
const argv = process.argv.slice(2);
const getArg = (flag, dflt) => {
  const i = argv.indexOf(flag);
  return i >= 0 && argv[i + 1] !== undefined ? argv[i + 1] : dflt;
};
const TIER = (getArg('--tier', 'a') || 'a').toLowerCase();
if (TIER !== 'a' && TIER !== 'b') {
  process.stderr.write(`teamkb-tailnet-probe: unknown --tier ${TIER} (use a or b)\n`);
  process.exit(64);
}
const JSON_OUT = argv.includes('--json');
const CJS =
  getArg('--cjs', process.env.TEAMKB_PROBE_CJS) ||
  `${process.env.HOME}/.claude/plugins/marketplaces/claude-code-plugins-plus/plugins/mcp/governed-second-brain/plugin-runtime/governed-brain.cjs`;

const API_URL = process.env.TEAMKB_API_URL || '';
const API_TOKEN = process.env.TEAMKB_API_TOKEN || '';
const TENANT_ID = process.env.TEAMKB_TENANT_ID || '';

function isTailnetUrl(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return false;
    if (url.username || url.password) return false;
    const octets = url.hostname.split('.').map(Number);
    return (
      octets.length === 4 &&
      octets.every((octet) => Number.isInteger(octet) && octet >= 0 && octet <= 255) &&
      octets[0] === 100 &&
      octets[1] >= 64 &&
      octets[1] <= 127
    );
  } catch {
    return false;
  }
}

// ── report plumbing ──────────────────────────────────────────────────────────
const checks = [];
const check = (name, pass, detail) => {
  checks.push({ name, pass: !!pass, detail: detail ?? '' });
  return !!pass;
};
function finish() {
  const failed = checks.filter((c) => !c.pass);
  const ok = failed.length === 0;
  if (JSON_OUT) {
    process.stdout.write(JSON.stringify({ ok, tier: TIER, apiUrl: API_URL, checks }) + '\n');
  } else {
    process.stdout.write(`## teamkb tailnet probe — tier ${TIER.toUpperCase()} — ${ok ? 'PASS' : 'FAIL'}\n`);
    process.stdout.write(`apiUrl=${API_URL} tenant=${TENANT_ID || '(default)'} cjs=${CJS}\n`);
    for (const c of checks) process.stdout.write(`  ${c.pass ? '✓' : '✗'} ${c.name}${c.detail ? ' — ' + c.detail : ''}\n`);
    if (!ok) process.stdout.write(`FAILED: ${failed.map((c) => c.name).join(', ')}\n`);
  }
  process.exit(ok ? 0 : 1);
}
const die = (msg) => {
  check('probe-ran', false, msg);
  finish();
};

// ── pre-flight (fail closed) ─────────────────────────────────────────────────
if (!API_URL) die('TEAMKB_API_URL is unset — cannot run the tailnet probe');
if (!API_TOKEN) die('TEAMKB_API_TOKEN is unset — a real per-user token is required');
// Anti-loopback: a tailnet proof MUST NOT be talking to localhost. Tailnet IPs are
// 100.64.0.0/10 (CGNAT); fail closed outside that exact range.
if (!isTailnetUrl(API_URL)) {
  die(`anti-loopback guard: TEAMKB_API_URL=${API_URL} is not a tailnet (100.64.0.0/10) host — a loopback probe proves nothing about the tailnet`);
}

// ── minimal MCP stdio client (newline-delimited JSON-RPC 2.0) ────────────────
function mcpClient() {
  const child = spawn(process.execPath, [CJS], {
    env: { ...process.env, TEAMKB_API_URL: API_URL, TEAMKB_API_TOKEN: API_TOKEN, ...(TENANT_ID ? { TEAMKB_TENANT_ID: TENANT_ID } : {}) },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  let buf = '';
  const pending = new Map();
  let stderr = '';
  child.stderr.on('data', (d) => { stderr += d.toString(); });
  child.stdout.on('data', (d) => {
    buf += d.toString();
    let nl;
    while ((nl = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (!line) continue;
      let msg;
      try { msg = JSON.parse(line); } catch { continue; } // ignore non-JSON log noise
      if (msg.id !== undefined && pending.has(msg.id)) {
        const { resolve } = pending.get(msg.id);
        pending.delete(msg.id);
        resolve(msg);
      }
    }
  });
  let nextId = 1;
  const send = (method, params, isNotify = false) =>
    new Promise((resolve, reject) => {
      const id = isNotify ? undefined : nextId++;
      const payload = { jsonrpc: '2.0', method, ...(params ? { params } : {}), ...(isNotify ? {} : { id }) };
      if (!isNotify) {
        const timer = setTimeout(() => { pending.delete(id); reject(new Error(`timeout waiting for ${method}`)); }, 20000);
        pending.set(id, { resolve: (m) => { clearTimeout(timer); resolve(m); } });
      }
      child.stdin.write(JSON.stringify(payload) + '\n');
      if (isNotify) resolve(undefined);
    });
  return {
    child,
    getStderr: () => stderr,
    async initialize() {
      const r = await send('initialize', { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'teamkb-tailnet-probe', version: '1.0.0' } });
      await send('notifications/initialized', undefined, true);
      return r;
    },
    async callTool(name, args = {}) {
      const r = await send('tools/call', { name, arguments: args });
      // tools/call result: { result: { content: [{type:'text', text:'<json>'}], isError? } }
      if (r.error) return { _rpcError: r.error };
      const content = r.result?.content ?? [];
      const text = content.find((c) => c.type === 'text')?.text ?? '';
      let parsed;
      try { parsed = JSON.parse(text); } catch { parsed = { _raw: text }; }
      return { _isError: !!r.result?.isError, ...parsed };
    },
    close() { try { child.stdin.end(); child.kill('SIGTERM'); } catch { /* ignore */ } },
  };
}

// ── Tier A: the daily connection canary ──────────────────────────────────────
async function runTierA(mcp) {
  const s = await mcp.callTool('brain_status');
  // brain_status returns { mode, apiUrl, tokenSet, healthy, version }
  check('team-mode', s.mode === 'team', `mode=${s.mode}`);
  check('healthy', s.healthy === true, `healthy=${s.healthy}`);
  check('token-set', s.tokenSet === true, `tokenSet=${s.tokenSet}`);
  check('apiUrl-is-tailnet', typeof s.apiUrl === 'string' && isTailnetUrl(s.apiUrl), `apiUrl=${s.apiUrl}`);
  check('version-present', typeof s.version === 'string' && s.version.length > 0, `version=${s.version}`);

  // Health is public and tokenSet only proves that a value exists. A small
  // search inside the token's isolated synthetic tenant is the read-only proof
  // that this member token is actually accepted, without granting it team data.
  const search = await mcp.callTool('brain_search', {
    query: 'authentication canary sentinel',
    limit: 1,
  });
  check(
    'member-token-authenticated',
    !search._isError &&
      !search._rpcError &&
      search.source === 'brain-api' &&
      Number.isInteger(search.count),
    `source=${search.source ?? 'none'} count=${search.count ?? 'none'}`,
  );
}

// ── Tier B: the member write path, end to end (6ps.4) ────────────────────────
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const apiBase = () => API_URL.replace(/\/+$/, '');

async function http(path, { method = 'GET', token = API_TOKEN, body } = {}) {
  const headers = { accept: 'application/json' };
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(`${apiBase()}${path}`, {
    method,
    headers,
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
    signal: AbortSignal.timeout(20000),
  });
  let json = null;
  try { json = await res.json(); } catch { /* status is what matters */ }
  return { status: res.status, json };
}

async function runTierB(mcp) {
  await runTierA(mcp);

  // A fresh nonce per run, so the capture below is a NEW proposal every time and
  // its absence from curated search means something. Plain words only: nothing
  // here may look like a secret, an address or a name to the disclosure gates.
  const nonce = `tierbprobe${Date.now().toString(36)}${Math.random().toString(36).slice(2, 8)}`;
  const title = `Synthetic tailnet probe ${nonce}`;
  const content =
    `Synthetic member capture ${nonce} written by the tier B tailnet probe. ` +
    'It proves the proposal path from a separate node and must never be promoted.';

  // (1) The capture is accepted as a proposal, under a deterministic id.
  const first = await mcp.callTool('brain_capture', { title, content, category: 'reference' });
  const id = typeof first.candidateId === 'string' ? first.candidateId : '';
  const tenant = typeof first.tenantId === 'string' && first.tenantId ? first.tenantId : TENANT_ID;
  check(
    'capture-accepted-as-proposal',
    first.ok === true && first.intake === 'created' && UUID_RE.test(id),
    `ok=${first.ok} intake=${first.intake ?? 'none'} id=${id || 'none'}${first.error ? ' error=' + first.error : ''}`,
  );

  // (2) The same capture again collapses onto the same id; no duplicate.
  const second = await mcp.callTool('brain_capture', { title, content, category: 'reference' });
  check(
    'capture-idempotent',
    second.ok === true && second.candidateId === id && second.intake === 'already_exists',
    `ok=${second.ok} sameId=${second.candidateId === id} intake=${second.intake ?? 'none'}`,
  );

  // (3) THE SIGNAL: an ungoverned proposal is not retrievable as curated memory.
  const search = await mcp.callTool('brain_search', { query: nonce, scope: 'curated', limit: 5 });
  check(
    'proposal-not-in-curated-search',
    !search._isError && !search._rpcError && search.source === 'brain-api' && search.count === 0,
    `source=${search.source ?? 'none'} count=${search.count ?? 'none'}`,
  );

  // (4) The server, not just the client, refuses a member promote. Asked directly,
  // so the check does not depend on which plugin release hides admin tools.
  if (id) {
    const promote = await http(
      `/api/candidates/${encodeURIComponent(id)}/promote?tenantId=${encodeURIComponent(tenant)}`,
      { method: 'POST', body: { reason: 'tier B probe: a member promote must be refused', actorType: 'ai' } },
    );
    check('server-refuses-member-promote', promote.status === 403, `status=${promote.status}`);
  } else {
    check('server-refuses-member-promote', false, 'no candidate id to test against');
  }

  // (5) A member reading the raw (pre-governance) inbox is refused, even for its
  // own fresh proposal.
  if (id) {
    const raw = await http(`/api/candidates/${encodeURIComponent(id)}?tenantId=${encodeURIComponent(tenant)}`);
    check('member-cannot-read-raw-inbox', raw.status === 403, `status=${raw.status}`);
  } else {
    check('member-cannot-read-raw-inbox', false, 'no candidate id to test against');
  }

  // (6) Naming a tenant the token is not bound to is refused, not silently
  // narrowed. The probe tenant is never a real team's, so any other name works.
  const otherTenant = `${tenant}-not-mine`;
  const crossTenant = await http('/api/search', {
    method: 'POST',
    body: { query: nonce, tenantId: otherTenant, limit: 1 },
  });
  check('other-tenant-refused', crossTenant.status === 403, `status=${crossTenant.status}`);

  // (7) A token the server never issued is refused.
  const stranger = await http('/api/auth/whoami', { token: `tier-b-unknown-${nonce}` });
  check('unknown-token-refused', stranger.status === 401, `status=${stranger.status}`);

  // (8) The governance chain re-walk reports no tamper signatures.
  const tip = await http('/api/audit/receipt-tip');
  const integrity = tip.json?.integrity ?? {};
  check(
    'audit-chain-no-tamper-signatures',
    tip.status === 200 && integrity.status === 'no_tamper_signatures' && integrity.tamperBreaks === 0,
    `status=${tip.status} integrity=${integrity.status ?? 'none'} tamperBreaks=${integrity.tamperBreaks ?? 'none'}`,
  );
}

// ── main ─────────────────────────────────────────────────────────────────────
(async () => {
  const mcp = mcpClient();
  const budgetMs = TIER === 'b' ? 120000 : 45000;
  const guard = setTimeout(() => { check('overall-timeout', false, `probe exceeded ${budgetMs / 1000}s`); mcp.close(); finish(); }, budgetMs);
  try {
    await mcp.initialize();
    if (TIER === 'b') await runTierB(mcp);
    else await runTierA(mcp);
  } catch (e) {
    check('probe-ran', false, `${e instanceof Error ? e.message : String(e)}; stderr tail: ${mcp.getStderr().slice(-300)}`);
  } finally {
    clearTimeout(guard);
    mcp.close();
    finish();
  }
})();
