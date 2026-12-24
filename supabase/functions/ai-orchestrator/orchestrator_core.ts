// ──────────────────────────────────────────────────────────────
// Hybrid AI Orchestrator Core
// Deterministic Financial Validation, User Spending Profile,
// and LLM Consistency Evaluation (shared with unit tests).
// ──────────────────────────────────────────────────────────────

export const RENDER_BASE_URL = "https://budget-buddy-neural-network.onrender.com";
export const OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions";
export const DEFAULT_LLM_MODEL = "meta-llama/llama-3.3-70b-instruct";

export interface FinancialSnapshot {
  total_income: number;
  total_expenditure: number;
  current_month_income: number;
  current_month_spending: number;
  category_expenditure: Record<string, number>;
  monthly_budget: number | null;
  budget_utilization_pct: number | null;
  remaining_budget: number | null;
  savings_target_total: number;
  savings_current_total: number;
  active_loans_count: number;
  total_monthly_emi: number;
  total_loan_outstanding: number;
  investments_invested: number;
  investments_current: number;
  investments_pnl: number;
  historical_monthly_expenses: number[];
}

export interface ValidationResult {
  status: "consistent" | "inconsistent" | "unverified";
  checks_passed: boolean;
  discrepancies: string[];
  financial_snapshot: FinancialSnapshot;
}

export interface UserSpendingProfile {
  top_categories: Array<{ category: string; amount: number; share_pct: number }>;
  avg_monthly_spending: number;
  food_spending_trend: number;
  shopping_frequency: number;
  recurring_payments: string[];
  savings_rate: number;
}

export interface LlmEvaluationOutput {
  agrees_with_nn: boolean;
  ai_explanation: string;
  warnings: string[];
}

function round2(n: number): number {
  return Math.round(n * 100) / 100;
}

function todayIST(): string {
  const now = new Date();
  const ist = new Date(now.getTime() + 5.5 * 60 * 60 * 1000);
  return ist.toISOString().slice(0, 10);
}

/**
 * Deterministic Financial Validation Engine.
 * Computes exact mathematical totals from stored Supabase records.
 */
export function computeFinancialSnapshot(params: {
  transactions: any[];
  budgets: any[];
  goals: any[];
  loans: any[];
  investments: any[];
  todayStr?: string;
}): FinancialSnapshot {
  const today = params.todayStr ?? todayIST();
  const currentMonthPrefix = today.slice(0, 7); // YYYY-MM

  let totalIncome = 0;
  let totalExpenditure = 0;
  let currentMonthIncome = 0;
  let currentMonthSpending = 0;
  const categoryExpenditure: Record<string, number> = {};
  const monthlyExpenseMap: Record<string, number> = {};

  for (const tx of params.transactions ?? []) {
    const amt = Number(tx.amount ?? 0);
    if (!Number.isFinite(amt) || amt <= 0) continue;
    const dateStr = String(tx.transaction_date ?? "");
    const monthKey = dateStr.length >= 7 ? dateStr.slice(0, 7) : "";
    const isCurrentMonth = monthKey === currentMonthPrefix;

    if (tx.type === "income") {
      totalIncome += amt;
      if (isCurrentMonth) currentMonthIncome += amt;
    } else if (tx.type === "expense") {
      totalExpenditure += amt;
      if (isCurrentMonth) currentMonthSpending += amt;
      const cat = String(tx.categories?.name ?? tx.category_name ?? "Other");
      categoryExpenditure[cat] = round2((categoryExpenditure[cat] ?? 0) + amt);
      if (monthKey) {
        monthlyExpenseMap[monthKey] = round2((monthlyExpenseMap[monthKey] ?? 0) + amt);
      }
    }
  }

  const sortedMonths = Object.keys(monthlyExpenseMap).sort();
  const historicalMonthlyExpenses = sortedMonths
    .slice(-6)
    .map((m) => monthlyExpenseMap[m]);

  // Budget utilization & remaining budget
  let monthlyBudget: number | null = null;
  if ((params.budgets ?? []).length > 0) {
    const overall = params.budgets.find((b) => b.category_id == null);
    if (overall) {
      monthlyBudget = Number(overall.amount ?? 0);
    } else {
      monthlyBudget = params.budgets.reduce(
        (sum: number, b: any) => sum + Number(b.amount ?? 0),
        0
      );
    }
  }
  const budgetUtilizationPct =
    monthlyBudget && monthlyBudget > 0
      ? round2((currentMonthSpending / monthlyBudget) * 100)
      : null;
  const remainingBudget =
    monthlyBudget != null ? round2(monthlyBudget - currentMonthSpending) : null;

  // Savings goals
  let savingsTargetTotal = 0;
  let savingsCurrentTotal = 0;
  for (const g of params.goals ?? []) {
    savingsTargetTotal += Number(g.target_amount ?? 0);
    savingsCurrentTotal += Number(g.current_amount ?? 0);
  }

  // Active loans & EMI balances (with 0% interest guard)
  let activeLoansCount = 0;
  let totalMonthlyEmi = 0;
  let totalLoanOutstanding = 0;
  const tYear = parseInt(today.slice(0, 4), 10);
  const tMonth = parseInt(today.slice(5, 7), 10);

  for (const l of params.loans ?? []) {
    if (l.status !== "active") continue;
    activeLoansCount++;
    const principal = Number(l.principal ?? 0);
    const annualRate = Number(l.interest_rate ?? 0);
    const emi = Number(l.emi_amount ?? 0);
    const tenure = Number(l.tenure_months ?? 0);
    const startDate = String(l.start_date ?? today);

    totalMonthlyEmi += emi;

    const sYear = parseInt(startDate.slice(0, 4), 10);
    const sMonth = parseInt(startDate.slice(5, 7), 10);
    const elapsed = (tYear - sYear) * 12 + (tMonth - sMonth);

    if (elapsed <= 0) {
      totalLoanOutstanding += principal;
    } else if (elapsed >= tenure) {
      totalLoanOutstanding += 0;
    } else {
      const r = annualRate / 12 / 100;
      if (r <= 0 || annualRate <= 0) {
        totalLoanOutstanding += Math.max(0, principal - emi * elapsed);
      } else {
        const factor = Math.pow(1 + r, elapsed);
        const bal = principal * factor - (emi * (factor - 1)) / r;
        totalLoanOutstanding += Math.max(0, bal);
      }
    }
  }

  // Investments P&L
  let investmentsInvested = 0;
  let investmentsCurrent = 0;
  for (const inv of params.investments ?? []) {
    investmentsInvested += Number(inv.invested_amount ?? 0);
    investmentsCurrent += Number(inv.current_value ?? 0);
  }

  return {
    total_income: round2(totalIncome),
    total_expenditure: round2(totalExpenditure),
    current_month_income: round2(currentMonthIncome),
    current_month_spending: round2(currentMonthSpending),
    category_expenditure: categoryExpenditure,
    monthly_budget: monthlyBudget != null ? round2(monthlyBudget) : null,
    budget_utilization_pct: budgetUtilizationPct,
    remaining_budget: remainingBudget,
    savings_target_total: round2(savingsTargetTotal),
    savings_current_total: round2(savingsCurrentTotal),
    active_loans_count: activeLoansCount,
    total_monthly_emi: round2(totalMonthlyEmi),
    total_loan_outstanding: round2(totalLoanOutstanding),
    investments_invested: round2(investmentsInvested),
    investments_current: round2(investmentsCurrent),
    investments_pnl: round2(investmentsCurrent - investmentsInvested),
    historical_monthly_expenses: historicalMonthlyExpenses,
  };
}

/**
 * Builds a user-isolated spending behavior profile from stored transactions.
 */
export function buildUserSpendingProfile(
  transactions: any[],
  snapshot: FinancialSnapshot
): UserSpendingProfile {
  const totalExp = snapshot.total_expenditure;
  const topCategories = Object.entries(snapshot.category_expenditure)
    .sort((a, b) => b[1] - a[1])
    .slice(0, 5)
    .map(([category, amount]) => ({
      category,
      amount: round2(amount),
      share_pct: totalExp > 0 ? round2((amount / totalExp) * 100) : 0,
    }));

  const hist = snapshot.historical_monthly_expenses;
  const avgMonthly =
    hist.length > 0
      ? round2(hist.reduce((a, b) => a + b, 0) / hist.length)
      : 0;

  let shoppingFreq = 0;
  let foodTotal = 0;
  const noteFreq: Record<string, number> = {};

  for (const tx of transactions ?? []) {
    if (tx.type !== "expense") continue;
    const cat = String(tx.categories?.name ?? tx.category_name ?? "").toLowerCase();
    if (cat.includes("shop")) shoppingFreq++;
    if (cat.includes("food") || cat.includes("dining")) {
      foodTotal += Number(tx.amount ?? 0);
    }
    const note = String(tx.note ?? "").trim();
    if (note.length >= 3) {
      const key = note.toLowerCase();
      noteFreq[key] = (noteFreq[key] ?? 0) + 1;
    }
  }

  const recurringPayments = Object.entries(noteFreq)
    .filter(([, count]) => count >= 2)
    .sort((a, b) => b[1] - a[1])
    .slice(0, 5)
    .map(([note]) => note);

  const savingsRate =
    snapshot.total_income > 0
      ? round2(
          ((snapshot.total_income - snapshot.total_expenditure) /
            snapshot.total_income) *
            100
        )
      : 0;

  return {
    top_categories: topCategories,
    avg_monthly_spending: avgMonthly,
    food_spending_trend: round2(foodTotal),
    shopping_frequency: shoppingFreq,
    recurring_payments: recurringPayments,
    savings_rate: savingsRate,
  };
}

/**
 * Validates Neural Network Category prediction against user categories & history.
 */
export function validateCategoryPrediction(params: {
  predictedCategory: string;
  amount: number;
  knownCategories: string[];
  snapshot: FinancialSnapshot;
}): ValidationResult {
  const discrepancies: string[] = [];
  const predLower = params.predictedCategory.trim().toLowerCase();
  const knownLower = params.knownCategories.map((c) => c.toLowerCase());

  if (!predLower) {
    discrepancies.push("Model returned an empty category label.");
  } else if (
    knownLower.length > 0 &&
    !knownLower.some((c) => c === predLower || c.includes(predLower) || predLower.includes(c))
  ) {
    discrepancies.push(
      `Predicted category "${params.predictedCategory}" does not match your configured categories.`
    );
  }

  if (params.amount <= 0) {
    discrepancies.push("Transaction amount must be positive.");
  }

  const status: ValidationResult["status"] =
    discrepancies.length > 0
      ? "inconsistent"
      : params.knownCategories.length === 0
      ? "unverified"
      : "consistent";

  return {
    status,
    checks_passed: status === "consistent",
    discrepancies,
    financial_snapshot: params.snapshot,
  };
}

/**
 * Validates Neural Network Forecast prediction against historical spending & budgets.
 */
export function validateForecastPrediction(params: {
  predictedValue: number;
  lagHistory: number[];
  snapshot: FinancialSnapshot;
}): ValidationResult {
  const discrepancies: string[] = [];
  const validHistory = params.lagHistory.filter((v) => Number.isFinite(v) && v > 0);

  if (params.predictedValue < 0 || !Number.isFinite(params.predictedValue)) {
    discrepancies.push("Forecast model returned a negative or invalid amount.");
  }

  if (validHistory.length < 2) {
    return {
      status: discrepancies.length > 0 ? "inconsistent" : "unverified",
      checks_passed: false,
      discrepancies: [
        ...discrepancies,
        "Fewer than 2 months of historical expense data available to validate forecast.",
      ],
      financial_snapshot: params.snapshot,
    };
  }

  const avg = validHistory.reduce((a, b) => a + b, 0) / validHistory.length;
  const maxHist = Math.max(...validHistory);

  if (params.predictedValue === 0 && avg > 0) {
    discrepancies.push(
      `Forecast is ₹0 despite an average monthly spend of ₹${Math.round(avg)}.`
    );
  } else if (maxHist > 0 && params.predictedValue > maxHist * 3) {
    discrepancies.push(
      `Forecast (₹${Math.round(params.predictedValue)}) is over 3x your highest recent month (₹${Math.round(maxHist)}).`
    );
  }

  const status: ValidationResult["status"] =
    discrepancies.length > 0 ? "inconsistent" : "consistent";

  return {
    status,
    checks_passed: status === "consistent",
    discrepancies,
    financial_snapshot: params.snapshot,
  };
}

/**
 * Validates Neural Network Anomaly prediction against user's real transaction baseline.
 */
export function validateAnomalyPrediction(params: {
  isAnomaly: boolean;
  amount: number;
  transactions: any[];
  snapshot: FinancialSnapshot;
}): ValidationResult {
  const discrepancies: string[] = [];
  const expenses = (params.transactions ?? [])
    .filter((t) => t.type === "expense" && Number(t.amount ?? 0) > 0)
    .map((t) => Number(t.amount));

  if (expenses.length < 5) {
    return {
      status: "unverified",
      checks_passed: false,
      discrepancies: [
        "Fewer than 5 historical expenses recorded; anomaly baseline is still forming.",
      ],
      financial_snapshot: params.snapshot,
    };
  }

  const avgExpense = expenses.reduce((a, b) => a + b, 0) / expenses.length;
  const maxExpense = Math.max(...expenses);

  if (params.isAnomaly && avgExpense > 0 && params.amount < avgExpense * 0.5) {
    discrepancies.push(
      `Model flagged ₹${Math.round(params.amount)} as unusual even though it is below your average expense (₹${Math.round(avgExpense)}).`
    );
  } else if (!params.isAnomaly && maxExpense > 0 && params.amount > avgExpense * 5 && params.amount > 10000) {
    discrepancies.push(
      `Model marked ₹${Math.round(params.amount)} as normal even though it is over 5x your average expense (₹${Math.round(avgExpense)}).`
    );
  }

  const status: ValidationResult["status"] =
    discrepancies.length > 0 ? "inconsistent" : "consistent";

  return {
    status,
    checks_passed: status === "consistent",
    discrepancies,
    financial_snapshot: params.snapshot,
  };
}

/**
 * Builds minimized, privacy-safe messages for LLM consistency evaluation.
 */
export function buildLlmEvaluationMessages(params: {
  predictionType: "category" | "expense_forecast" | "anomaly";
  nnOutput: Record<string, unknown>;
  validation: ValidationResult;
  profile: UserSpendingProfile;
}): Array<{ role: "system" | "user"; content: string }> {
  const systemPrompt = `You are Budget Buddy's AI Verification & Explanation Layer.
Evaluate the Neural Network prediction against deterministic financial validation data.
Rules:
1. NEVER invent, alter, or fabricate numerical predictions or confidence scores.
2. If validation.status is "inconsistent" or "unverified", explicitly mention the discrepancy or uncertainty.
3. Return ONLY valid JSON with keys: {"agrees_with_nn": boolean, "ai_explanation": string, "warnings": string[]}.
4. Keep ai_explanation concise (1-2 sentences, under 45 words), plain language, currency ₹.`;

  const minimizedContext = {
    prediction_type: params.predictionType,
    nn_output: params.nnOutput,
    validation_status: params.validation.status,
    discrepancies: params.validation.discrepancies,
    summary: {
      current_month_spending: params.validation.financial_snapshot.current_month_spending,
      monthly_budget: params.validation.financial_snapshot.monthly_budget,
      budget_utilization_pct: params.validation.financial_snapshot.budget_utilization_pct,
      avg_monthly_spending: params.profile.avg_monthly_spending,
      top_categories: params.profile.top_categories.slice(0, 3),
    },
  };

  return [
    { role: "system", content: systemPrompt },
    { role: "user", content: JSON.stringify(minimizedContext) },
  ];
}

/**
 * Parses and validates structured JSON from the LLM evaluator, falling back cleanly.
 */
export function parseLlmEvaluationResponse(
  rawContent: string,
  validation: ValidationResult
): LlmEvaluationOutput {
  try {
    const cleaned = rawContent
      .trim()
      .replace(/^```json\s*/i, "")
      .replace(/^```\s*/i, "")
      .replace(/```$/i, "")
      .trim();
    const parsed = JSON.parse(cleaned);
    if (
      parsed &&
      typeof parsed === "object" &&
      typeof parsed.ai_explanation === "string" &&
      parsed.ai_explanation.trim().length > 0
    ) {
      const warnings = Array.isArray(parsed.warnings)
        ? parsed.warnings.filter((w: unknown) => typeof w === "string" && w.trim().length > 0)
        : [];
      return {
        agrees_with_nn:
          typeof parsed.agrees_with_nn === "boolean"
            ? parsed.agrees_with_nn
            : validation.checks_passed,
        ai_explanation: parsed.ai_explanation.trim().slice(0, 320),
        warnings,
      };
    }
  } catch {
    // Fall through to deterministic fallback
  }

  return buildDeterministicFallbackExplanation(validation);
}

export function buildDeterministicFallbackExplanation(
  validation: ValidationResult
): LlmEvaluationOutput {
  if (validation.status === "inconsistent" && validation.discrepancies.length > 0) {
    return {
      agrees_with_nn: false,
      ai_explanation: validation.discrepancies[0],
      warnings: validation.discrepancies,
    };
  }
  if (validation.status === "unverified") {
    return {
      agrees_with_nn: true,
      ai_explanation:
        validation.discrepancies[0] ??
        "Prediction generated, but more transaction history is needed for full validation.",
      warnings: validation.discrepancies,
    };
  }
  return {
    agrees_with_nn: true,
    ai_explanation: "Neural network prediction is consistent with your stored financial records.",
    warnings: [],
  };
}
