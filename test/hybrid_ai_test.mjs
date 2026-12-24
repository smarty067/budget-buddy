// Comprehensive Test Suite for Hybrid AI Orchestration, Financial Validation,
// LLM Evaluation Fallback, User Profile, and Controlled Retraining Pipeline.
// Run with: node test/hybrid_ai_test.mjs

import {
  computeFinancialSnapshot,
  buildUserSpendingProfile,
  validateCategoryPrediction,
  validateForecastPrediction,
  validateAnomalyPrediction,
  parseLlmEvaluationResponse,
} from "../supabase/functions/ai-orchestrator/orchestrator_core.ts";

import {
  prepareValidatedDataset,
  checkDatasetQuality,
  splitTrainEval,
  trainCandidateClassifier,
  evaluateClassifier,
  evaluatePromotionGate,
  planRollback,
} from "../scripts/ml_pipeline/pipeline_core.mjs";

let passed = 0;
let failed = 0;

function assert(condition, name, details = "") {
  if (condition) {
    passed++;
    console.log(`[PASS] ${name}`);
  } else {
    failed++;
    console.error(`[FAIL] ${name} ${details ? "- " + details : ""}`);
  }
}

console.log("=== 1. Deterministic Financial Validation Engine ===");

const sampleTxs = [
  { type: "income", amount: 60000, transaction_date: "2026-12-01", note: "Salary", categories: { name: "Salary" } },
  { type: "expense", amount: 1200, transaction_date: "2026-12-03", note: "Swiggy", categories: { name: "Food" } },
  { type: "expense", amount: 800, transaction_date: "2026-12-05", note: "Swiggy", categories: { name: "Food" } },
  { type: "expense", amount: 3500, transaction_date: "2026-12-10", note: "Amazon", categories: { name: "Shopping" } },
  { type: "expense", amount: 15000, transaction_date: "2026-11-15", note: "Rent", categories: { name: "Bills" } },
  { type: "expense", amount: 14000, transaction_date: "2026-10-15", note: "Rent", categories: { name: "Bills" } },
];

const snapshot = computeFinancialSnapshot({
  transactions: sampleTxs,
  budgets: [{ amount: 25000, category_id: null }],
  goals: [{ target_amount: 50000, current_amount: 20000 }],
  loans: [{ principal: 12000, interest_rate: 0, emi_amount: 1000, tenure_months: 12, start_date: "2026-10-01", status: "active" }],
  investments: [{ invested_amount: 10000, current_value: 11500 }],
  todayStr: "2026-12-24",
});

assert(snapshot.total_income === 60000, "Computes total income accurately");
assert(snapshot.total_expenditure === 34500, "Computes total expenditure accurately");
assert(snapshot.current_month_spending === 5500, "Computes current month spending accurately");
assert(snapshot.remaining_budget === 19500, "Computes remaining budget accurately");
assert(snapshot.investments_pnl === 1500, "Computes investment P&L accurately");
assert(snapshot.total_loan_outstanding === 10000, "Computes 0% loan outstanding accurately");
assert(snapshot.historical_monthly_expenses.length === 3, "Groups 3 months of expense history");

console.log("\n=== 2. Personalized User Spending Profile ===");
const profile = buildUserSpendingProfile(sampleTxs, snapshot);
assert(profile.top_categories[0].category === "Bills", "Identifies top spending category");
assert(profile.recurring_payments.includes("swiggy"), "Detects recurring payment note 'swiggy'");
assert(profile.shopping_frequency === 1, "Tracks shopping frequency");

console.log("\n=== 3. Contradictory NN Outputs & Missing History ===");
const consistentForecast = validateForecastPrediction({
  predictedValue: 13500,
  lagHistory: snapshot.historical_monthly_expenses,
  snapshot,
});
assert(consistentForecast.status === "consistent", "Accepts consistent forecast");

const contradictoryZeroForecast = validateForecastPrediction({
  predictedValue: 0,
  lagHistory: [14000, 15000],
  snapshot,
});
assert(
  contradictoryZeroForecast.status === "inconsistent" &&
    contradictoryZeroForecast.discrepancies.length > 0,
  "Flags contradictory ₹0 forecast when historical spending exists"
);

const missingHistoryForecast = validateForecastPrediction({
  predictedValue: 5000,
  lagHistory: [5500],
  snapshot,
});
assert(missingHistoryForecast.status === "unverified", "Marks <2 months history as unverified");

const contradictoryAnomaly = validateAnomalyPrediction({
  isAnomaly: true,
  amount: 200,
  transactions: sampleTxs,
  snapshot,
});
assert(contradictoryAnomaly.status === "inconsistent", "Flags contradictory anomaly on tiny expense");

const unknownCategory = validateCategoryPrediction({
  predictedCategory: "CryptocurrencyFutures",
  amount: 500,
  knownCategories: ["Food", "Transport", "Shopping"],
  snapshot,
});
assert(unknownCategory.status === "inconsistent", "Flags category not in configured categories");

console.log("\n=== 4. Invalid LLM Response Fallback ===");
const fallbackEval = parseLlmEvaluationResponse("NOT VALID JSON {{{", contradictoryZeroForecast);
assert(
  fallbackEval.agrees_with_nn === false &&
    fallbackEval.ai_explanation.includes("₹0"),
  "Falls back cleanly to deterministic discrepancy explanation on invalid LLM JSON"
);

console.log("\n=== 5. Controlled Retraining, Evaluation, Versioning & Rollback ===");
const rawFeedback = [
  { is_validated: true, corrected_label: "Food", location: "Swiggy order", amount: 350 },
  { is_validated: true, corrected_label: "Food", location: "Zomato dinner", amount: 480 },
  { is_validated: true, corrected_label: "Food", location: "Dominos pizza", amount: 600 },
  { is_validated: true, corrected_label: "Food", location: "Chai Point", amount: 120 },
  { is_validated: true, corrected_label: "Food", location: "Swiggy Instamart", amount: 410 },
  { is_validated: true, corrected_label: "Transport", location: "Uber ride", amount: 280 },
  { is_validated: true, corrected_label: "Transport", location: "Ola cab", amount: 320 },
  { is_validated: true, corrected_label: "Transport", location: "Metro card", amount: 500 },
  { is_validated: true, corrected_label: "Transport", location: "Uber airport", amount: 750 },
  { is_validated: true, corrected_label: "Transport", location: "Rapido bike", amount: 90 },
  { is_validated: false, corrected_label: "Other", location: "Unvalidated", amount: 100 },
  { is_validated: true, corrected_label: "", location: "Bad label", amount: -10 },
];

const dataset = prepareValidatedDataset(rawFeedback);
assert(dataset.length === 10, "Filters out unvalidated & malformed feedback rows");
const quality = checkDatasetQuality(dataset, 10, 2);
assert(quality.ok === true, "Dataset passes quality check");

const { train, evalSet } = splitTrainEval(dataset);
const model = trainCandidateClassifier(train);
const metrics = evaluateClassifier(model, evalSet);
assert(metrics.accuracy >= 0.5 && metrics.f1 >= 0.5, "Trained candidate achieves >= 0.5 accuracy & F1");

const approvedGate = evaluatePromotionGate(metrics, { accuracy: 0.5, f1: 0.5 });
assert(approvedGate.approved === true, "Promotion gate approves improving candidate");

const rejectedGate = evaluatePromotionGate({ accuracy: 0.4, f1: 0.4 }, { accuracy: 0.7, f1: 0.7 });
assert(rejectedGate.approved === false && rejectedGate.decision === "rejected", "Promotion gate rejects worse candidate");

const rollbackOk = planRollback(
  [
    { version: "v1.0.0-render", status: "archived", is_active: false },
    { version: "v1.1.0", status: "active", is_active: true },
    { version: "v1.2.0-bad", status: "rejected", is_active: false },
  ],
  "v1.0.0-render"
);
assert(rollbackOk.ok === true && rollbackOk.newActive === "v1.0.0-render", "Plans rollback to valid archived version");

const rollbackRejected = planRollback(
  [{ version: "v1.2.0-bad", status: "rejected", is_active: false }],
  "v1.2.0-bad"
);
assert(rollbackRejected.ok === false, "Blocks rollback to rejected model version");

console.log(`\nTotal: ${passed} PASSED, ${failed} FAILED`);
if (failed > 0) process.exit(1);
