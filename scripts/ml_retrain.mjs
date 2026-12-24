#!/usr/bin/env node
/**
 * Controlled Retraining & Rollback CLI for Budget Buddy ML Models.
 *
 * Usage:
 *   node scripts/ml_retrain.mjs --retrain
 *   node scripts/ml_retrain.mjs --rollback v1.0.0-render
 *
 * Required env vars:
 *   SUPABASE_URL
 *   SUPABASE_SERVICE_ROLE_KEY
 */

import {
  prepareValidatedDataset,
  checkDatasetQuality,
  splitTrainEval,
  trainCandidateClassifier,
  evaluateClassifier,
  evaluatePromotionGate,
  planRollback,
} from "./ml_pipeline/pipeline_core.mjs";

const supabaseUrl = (process.env.SUPABASE_URL ?? "").trim();
const serviceKey = (process.env.SUPABASE_SERVICE_ROLE_KEY ?? "").trim();

if (!supabaseUrl || !serviceKey) {
  console.error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY env vars.");
  process.exit(1);
}

const args = process.argv.slice(2);
const headers = {
  apikey: serviceKey,
  Authorization: `Bearer ${serviceKey}`,
  "Content-Type": "application/json",
};

async function sbFetch(path, options = {}) {
  const res = await fetch(`${supabaseUrl}/rest/v1/${path}`, {
    ...options,
    headers: { ...headers, ...(options.headers ?? {}) },
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`Supabase HTTP ${res.status}: ${text}`);
  }
  return text ? JSON.parse(text) : null;
}

async function runRollback(targetVersion) {
  const versions = await sbFetch(
    "ml_model_versions?model_name=eq.category_classifier&select=*"
  );
  const plan = planRollback(versions, targetVersion);
  if (!plan.ok) {
    console.error("Rollback aborted:", plan.reason);
    process.exit(1);
  }

  await sbFetch(
    "ml_model_versions?model_name=eq.category_classifier&is_active=eq.true",
    {
      method: "PATCH",
      body: JSON.stringify({ is_active: false, status: "archived" }),
    }
  );
  await sbFetch(
    `ml_model_versions?model_name=eq.category_classifier&version=eq.${encodeURIComponent(targetVersion)}`,
    {
      method: "PATCH",
      body: JSON.stringify({
        is_active: true,
        status: "active",
        promoted_at: new Date().toISOString(),
      }),
    }
  );
  await sbFetch("ml_training_events", {
    method: "POST",
    body: JSON.stringify({
      model_name: "category_classifier",
      candidate_version: targetVersion,
      baseline_version: plan.previousActive,
      sample_count: 0,
      decision: "rolled_back",
      reason: `Manual rollback from ${plan.previousActive} to ${targetVersion}`,
      triggered_by: "manual_cli",
    }),
  });
  console.log(`Rolled back active category_classifier to ${targetVersion}`);
}

async function runRetrain() {
  const feedback = await sbFetch(
    "ml_feedback?is_validated=eq.true&feedback_type=in.(category_correction,category_confirmation)&select=*"
  );
  const dataset = prepareValidatedDataset(feedback);
  const quality = checkDatasetQuality(dataset);
  if (!quality.ok) {
    console.log("Retraining skipped:", quality.reason);
    return;
  }

  const { train, evalSet } = splitTrainEval(dataset);
  const candidate = trainCandidateClassifier(train);
  const metricsAfter = evaluateClassifier(candidate, evalSet);

  const activeRows = await sbFetch(
    "ml_model_versions?model_name=eq.category_classifier&is_active=eq.true&select=*"
  );
  const baseline = activeRows[0] ?? { version: "v1.0.0-render", metrics: {} };
  const gate = evaluatePromotionGate(metricsAfter, baseline.metrics);
  const candidateVersion = `v1.${Date.now()}`;

  await sbFetch("ml_model_versions", {
    method: "POST",
    body: JSON.stringify({
      model_name: "category_classifier",
      version: candidateVersion,
      metrics: metricsAfter,
      status: gate.approved ? "active" : "rejected",
      is_active: gate.approved,
      notes: gate.reason,
      promoted_at: gate.approved ? new Date().toISOString() : null,
    }),
  });

  if (gate.approved && baseline.id) {
    await sbFetch(`ml_model_versions?id=eq.${baseline.id}`, {
      method: "PATCH",
      body: JSON.stringify({ is_active: false, status: "archived" }),
    });
  }

  await sbFetch("ml_training_events", {
    method: "POST",
    body: JSON.stringify({
      model_name: "category_classifier",
      candidate_version: candidateVersion,
      baseline_version: baseline.version,
      sample_count: dataset.length,
      metrics_before: baseline.metrics ?? {},
      metrics_after: metricsAfter,
      decision: gate.decision,
      reason: gate.reason,
      triggered_by: "manual_cli",
    }),
  });

  console.log("Retraining finished:", { candidateVersion, ...gate, metricsAfter });
}

const rollbackIdx = args.indexOf("--rollback");
if (rollbackIdx !== -1 && args[rollbackIdx + 1]) {
  await runRollback(args[rollbackIdx + 1]);
} else {
  await runRetrain();
}
