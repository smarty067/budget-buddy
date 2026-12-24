// ──────────────────────────────────────────────────────────────
// Controlled ML Retraining, Evaluation, Versioning & Rollback Core
// Never auto-deploys untested or degraded candidate models.
// ──────────────────────────────────────────────────────────────

/**
 * 1. Clean & validate labelled feedback examples.
 * Drops malformed, missing-label, or non-positive amount records.
 */
export function prepareValidatedDataset(rawFeedbackRows) {
  if (!Array.isArray(rawFeedbackRows)) return [];

  const cleaned = [];
  for (const row of rawFeedbackRows) {
    if (!row || row.is_validated === false) continue;
    const label = typeof row.corrected_label === "string"
      ? row.corrected_label.trim()
      : "";
    const location = typeof row.location === "string"
      ? row.location.trim().toLowerCase()
      : "";
    const amount = Number(row.amount ?? 0);

    if (!label || !location || !Number.isFinite(amount) || amount <= 0) {
      continue;
    }

    cleaned.push({
      id: row.id ?? null,
      user_id: row.user_id ?? null,
      label,
      location,
      amount,
      tokens: tokenizeLocation(location),
    });
  }
  return cleaned;
}

export function tokenizeLocation(text) {
  return String(text ?? "")
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .split(/\s+/)
    .filter((t) => t.length >= 2);
}

/**
 * 2. Check data quality before training.
 */
export function checkDatasetQuality(dataset, minSamples = 10, minClasses = 2) {
  if (!Array.isArray(dataset) || dataset.length < minSamples) {
    return {
      ok: false,
      reason: `Insufficient validated samples (${dataset?.length ?? 0} < ${minSamples}).`,
    };
  }
  const uniqueLabels = new Set(dataset.map((d) => d.label));
  if (uniqueLabels.size < minClasses) {
    return {
      ok: false,
      reason: `Insufficient label diversity (${uniqueLabels.size} < ${minClasses} classes).`,
    };
  }
  return { ok: true, sampleCount: dataset.length, classCount: uniqueLabels.size };
}

/**
 * 3. Deterministic train/eval split (80% train, 20% eval).
 */
export function splitTrainEval(dataset, evalRatio = 0.2) {
  const train = [];
  const evalSet = [];
  for (let i = 0; i < dataset.length; i++) {
    if (i % Math.round(1 / evalRatio) === 0 && evalSet.length < Math.ceil(dataset.length * evalRatio)) {
      evalSet.push(dataset[i]);
    } else {
      train.push(dataset[i]);
    }
  }
  if (evalSet.length === 0 && train.length > 1) {
    evalSet.push(train.pop());
  }
  return { train, evalSet };
}

/**
 * 4. Train a lightweight Multinomial Naive Bayes candidate classifier
 * on cleaned token + amount-bucket features.
 */
export function trainCandidateClassifier(trainSet) {
  const classCounts = {};
  const tokenCounts = {};
  const vocab = new Set();

  for (const item of trainSet) {
    const c = item.label;
    classCounts[c] = (classCounts[c] ?? 0) + 1;
    if (!tokenCounts[c]) tokenCounts[c] = {};

    const features = [...item.tokens, amountBucket(item.amount)];
    for (const tok of features) {
      vocab.add(tok);
      tokenCounts[c][tok] = (tokenCounts[c][tok] ?? 0) + 1;
    }
  }

  const totalDocs = trainSet.length;
  const classes = Object.keys(classCounts);

  return {
    type: "multinomial_nb_candidate",
    classes,
    vocabSize: vocab.size,
    predict(sample) {
      const features = [...sample.tokens, amountBucket(sample.amount)];
      let bestClass = classes[0] ?? "Other";
      let bestScore = -Infinity;

      for (const c of classes) {
        let logProb = Math.log(classCounts[c] / totalDocs);
        const totalTokensInClass = Object.values(tokenCounts[c]).reduce(
          (a, b) => a + b,
          0
        );
        const denom = totalTokensInClass + vocab.size + 1;
        for (const tok of features) {
          const count = tokenCounts[c][tok] ?? 0;
          logProb += Math.log((count + 1) / denom);
        }
        if (logProb > bestScore) {
          bestScore = logProb;
          bestClass = c;
        }
      }
      return bestClass;
    },
  };
}

function amountBucket(amount) {
  if (amount < 200) return "amt_micro";
  if (amount < 1000) return "amt_small";
  if (amount < 5000) return "amt_medium";
  return "amt_large";
}

/**
 * 5. Compute Accuracy, Macro Precision, Recall, and F1-score on evalSet.
 */
export function evaluateClassifier(model, evalSet) {
  if (!evalSet || evalSet.length === 0) {
    return { accuracy: 0, precision: 0, recall: 0, f1: 0, total: 0 };
  }

  const labels = Array.from(new Set(evalSet.map((e) => e.label)));
  let correct = 0;
  const tp = {};
  const fp = {};
  const fn = {};

  for (const l of labels) {
    tp[l] = 0;
    fp[l] = 0;
    fn[l] = 0;
  }

  for (const sample of evalSet) {
    const pred = model.predict(sample);
    if (pred === sample.label) {
      correct++;
      tp[sample.label] = (tp[sample.label] ?? 0) + 1;
    } else {
      fp[pred] = (fp[pred] ?? 0) + 1;
      fn[sample.label] = (fn[sample.label] ?? 0) + 1;
    }
  }

  let precisionSum = 0;
  let recallSum = 0;
  let f1Sum = 0;

  for (const l of labels) {
    const p = tp[l] + fp[l] > 0 ? tp[l] / (tp[l] + fp[l]) : 0;
    const r = tp[l] + fn[l] > 0 ? tp[l] / (tp[l] + fn[l]) : 0;
    const f1 = p + r > 0 ? (2 * p * r) / (p + r) : 0;
    precisionSum += p;
    recallSum += r;
    f1Sum += f1;
  }

  const n = labels.length || 1;
  return {
    accuracy: round4(correct / evalSet.length),
    precision: round4(precisionSum / n),
    recall: round4(recallSum / n),
    f1: round4(f1Sum / n),
    total: evalSet.length,
  };
}

/**
 * 6. Controlled Promotion Gate:
 * Rejects any candidate that performs worse than baseline metrics.
 */
export function evaluatePromotionGate(candidateMetrics, baselineMetrics) {
  const baseAcc = Number(baselineMetrics?.accuracy ?? 0);
  const baseF1 = Number(baselineMetrics?.f1 ?? 0);

  if (candidateMetrics.accuracy < baseAcc || candidateMetrics.f1 < baseF1) {
    return {
      approved: false,
      decision: "rejected",
      reason: `Candidate underperformed baseline (acc ${candidateMetrics.accuracy} < ${baseAcc} or f1 ${candidateMetrics.f1} < ${baseF1}).`,
    };
  }

  if (candidateMetrics.accuracy < 0.5) {
    return {
      approved: false,
      decision: "rejected",
      reason: `Candidate accuracy (${candidateMetrics.accuracy}) is below minimum 0.50 threshold.`,
    };
  }

  return {
    approved: true,
    decision: "promoted",
    reason: `Candidate passed evaluation (acc=${candidateMetrics.accuracy}, f1=${candidateMetrics.f1}).`,
  };
}

/**
 * 7. Controlled Rollback Helper on in-memory or DB version list.
 */
export function planRollback(versions, targetVersion) {
  const target = versions.find((v) => v.version === targetVersion);
  if (!target) {
    return { ok: false, reason: `Version "${targetVersion}" not found in registry.` };
  }
  if (target.status === "rejected") {
    return { ok: false, reason: `Cannot roll back to rejected version "${targetVersion}".` };
  }
  return {
    ok: true,
    previousActive: versions.find((v) => v.is_active)?.version ?? null,
    newActive: target.version,
  };
}

function round4(n) {
  return Math.round(n * 10000) / 10000;
}
