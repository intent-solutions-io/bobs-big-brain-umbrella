#!/usr/bin/env node
/**
 * teamkb-precheck.mjs — read-only policy pre-check for /teamkb-compile candidates.
 *
 * Evaluates every candidate against all three layers the nightly capture path enforces:
 *
 *   1. layer-2 classifier + secret scanner  (@qmd-team-intent-kb/claude-runtime)
 *   2. repository-boundary disclosure filter (@qmd-team-intent-kb/common)
 *   3. every rule in the OPERATIVE tenant policy row (@qmd-team-intent-kb/policy-engine)
 *
 * The ruleset is the tenant's row in `governance_policies` (NOT the `local` seed row).
 * Reject-class rules mean the candidate would never be promoted; flag-class rules
 * mean it lands in the inbox with no chain row. Either way: report it, never
 * work around it.
 *
 * usage: node teamkb-precheck.mjs <candidates.json> <rules.json> <tenantId>
 *
 * BBB_REGISTRAR_ROOT (required) is a BUILT registrar checkout: the modules are
 * loaded from <root>/packages/<package>/dist. Use a reviewed, built copy, not a
 * working tree other people switch branches in.
 *
 * Input candidates.json: array of { title, content, category, filePaths?, subjects? }
 * Output: JSON on stdout: { results: [ { index, title, classification, secrets,
 *   disclosure, rules: [ {ruleId, outcome, reason} ], verdict, blocking } ] }
 */

import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);

const ROOT = process.env.BBB_REGISTRAR_ROOT?.trim();
if (!ROOT) {
  console.error('teamkb-precheck: BBB_REGISTRAR_ROOT is not set: point it at a built registrar checkout');
  process.exit(2);
}
const NM = `${ROOT}/packages`;

const { classifyContent } = await import(`${NM}/claude-runtime/dist/secrets/content-classifier.js`);
const { scanForSecrets } = await import(`${NM}/claude-runtime/dist/secrets/secret-scanner.js`);
const { scanForDisclosure, assertDisclosureClean } = await import(
  `${NM}/common/dist/disclosure-filter.js`
);

const policy = await import(`${NM}/policy-engine/dist/index.js`);

const EVALUATORS = {
  secret_detection: policy.evaluateSecretDetection,
  content_length: policy.evaluateContentLength,
  tenant_match: policy.evaluateTenantMatch,
  source_trust: policy.evaluateSourceTrust,
  relevance_score: policy.evaluateRelevanceScore,
  sensitivity_gate: policy.evaluateSensitivityGate,
  dedup_check: policy.evaluateDedupCheck,
  content_sanitization: policy.evaluateContentSanitization,
};

const [candidatesPath, rulesPath, tenantId] = process.argv.slice(2);
if (!candidatesPath || !rulesPath || !tenantId) {
  console.error('usage: teamkb-precheck.mjs <candidates.json> <rules.json> <tenantId>');
  process.exit(64);
}

const candidates = JSON.parse(readFileSync(candidatesPath, 'utf8'));
const rules = JSON.parse(readFileSync(rulesPath, 'utf8'));

const results = [];

for (const [index, c] of candidates.entries()) {
  // --- build the candidate EXACTLY as packages/claude-runtime/src/capture/candidate-builder.ts does
  const candidate = {
    schemaVersion: '1',
    id: `precheck-${index}`,
    status: 'inbox',
    source: 'mcp',
    content: c.content,
    title: c.title,
    category: c.category,
    trustLevel: 'medium',
    author: { type: 'ai', id: 'teamkb-precheck' },
    tenantId,
    metadata: {
      filePaths: c.filePaths ?? [],
      tags: [],
      projectContext: c.projectContext,
    },
    prePolicyFlags: { potentialSecret: false, lowConfidence: false, duplicateSuspect: false },
    capturedAt: new Date().toISOString(),
  };

  // --- layer 2: classifier + secret scanner (they read candidate.content)
  let classification = null;
  let secrets = [];
  try {
    classification = classifyContent(candidate.content);
    secrets = scanForSecrets(candidate.content);
  } catch (err) {
    classification = { error: String(err?.message ?? err) };
  }

  // --- layer 3: repository-boundary disclosure filter
  let disclosure = null;
  let disclosureError = null;
  try {
    assertDisclosureClean(candidate);
    const v = scanForDisclosure(candidate.content);
    disclosure = v ?? null;
  } catch (err) {
    disclosureError = String(err?.message ?? err);
  }

  // --- layer 1: every rule of the operative tenant policy
  const ruleOutcomes = [];
  const context = { candidate, tenantId, policy: { id: 'precheck', name: 'precheck', tenant_id: tenantId, rules } };
  for (const rule of rules) {
    const evaluator = EVALUATORS[rule.type];
    if (!evaluator) {
      ruleOutcomes.push({ ruleId: rule.id, outcome: 'skipped', reason: `no evaluator for type '${rule.type}'` });
      continue;
    }
    try {
      const res = evaluator(candidate, rule, context);
      ruleOutcomes.push({ ruleId: rule.id, outcome: res.outcome, reason: res.reason });
    } catch (err) {
      // A thrown TypeError is NOT a flag — it means the candidate was built wrong.
      ruleOutcomes.push({ ruleId: rule.id, outcome: 'error', reason: String(err?.message ?? err) });
    }
  }

  const piiFindings = classification?.piiFindings ?? [];
  const secretFindings = classification?.secretFindings ?? [];
  const ruleFails = ruleOutcomes.filter((r) => r.outcome === 'fail');
  const ruleFlags = ruleOutcomes.filter((r) => r.outcome === 'flag');
  const ruleErrors = ruleOutcomes.filter((r) => r.outcome === 'error');

  const blocking = [];
  if (secretFindings.length) blocking.push(`secret-detection: ${secretFindings.length} finding(s)`);
  if (secrets.length) blocking.push(`secret-scanner: ${secrets.length} finding(s)`);
  if (piiFindings.length) blocking.push(`pii: ${piiFindings.map((p) => p.id ?? p.type ?? 'finding').join(', ')}`);
  if (disclosureError) blocking.push(`disclosure: ${disclosureError}`);
  if (disclosure) blocking.push(`disclosure: ${disclosure.category ?? 'violation'}`);
  for (const f of ruleFails) blocking.push(`${f.ruleId}: ${f.reason}`);

  const flagged = ruleFlags.map((f) => `${f.ruleId}: ${f.reason}`);
  const errored = ruleErrors.map((f) => `${f.ruleId}: ${f.reason}`);

  results.push({
    index,
    title: c.title,
    classification: {
      piiFindings: piiFindings.map((p) => p.id ?? p.type ?? JSON.stringify(p)),
      secretFindings: secretFindings.map((s) => s.id ?? s.type ?? JSON.stringify(s)),
      classifierError: classification?.error ?? null,
    },
    secrets: secrets.map((s) => s.id ?? s.type ?? JSON.stringify(s)),
    disclosure,
    disclosureError,
    rules: ruleOutcomes,
    flagged,
    errored,
    blocking,
    verdict: blocking.length ? 'REJECT' : flagged.length ? 'FLAG' : errored.length ? 'ERROR' : 'PASS',
  });
}

process.stdout.write(JSON.stringify({ results }, null, 2));
