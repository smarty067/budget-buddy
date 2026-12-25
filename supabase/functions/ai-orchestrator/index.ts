import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

import {
  RENDER_BASE_URL,
  OPENROUTER_URL,
  DEFAULT_LLM_MODEL,
  computeFinancialSnapshot,
  buildUserSpendingProfile,
  validateCategoryPrediction,
  validateForecastPrediction,
  validateAnomalyPrediction,
  buildLlmEvaluationMessages,
  parseLlmEvaluationResponse,
  buildDeterministicFallbackExplanation,
  type ValidationResult,
} from "./orchestrator_core.ts";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const JSON_HEADERS = { ...CORS_HEADERS, "Content-Type": "application/json" };

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

interface ApiKeyCandidate {
  source: string;
  value: string;
}

function selectApiKey(): ApiKeyCandidate | null {
  const names = ["ML_API_KEY", "RENDER_API_KEY", "NEURAL_NETWORK_API_KEY"];
  for (const name of names) {
    const val = (Deno.env.get(name) ?? "").trim();
    if (val) {
      return { source: name, value: val };
    }
  }
  return null;
}

async function callRenderEndpoint(
  endpoint: string,
  payload: unknown,
  key: ApiKeyCandidate
): Promise<{
  ok: boolean;
  status: number;
  data: Record<string, unknown>;
  keySource: string;
  elapsedMs: number;
}> {
  const renderStart = Date.now();
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), 45_000);
  try {
    const res = await fetch(`${RENDER_BASE_URL}${endpoint}`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-API-Key": key.value,
      },
      body: JSON.stringify(payload ?? {}),
      signal: controller.signal,
    });
    const text = await res.text();
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = { raw: text.slice(0, 300) };
    }
    return {
      ok: res.ok,
      status: res.status,
      data: parsed,
      keySource: key.source,
      elapsedMs: Date.now() - renderStart,
    };
  } finally {
    clearTimeout(timeoutId);
  }
}

interface LlmEvalResult {
  agrees_with_nn: boolean;
  ai_explanation: string;
  warnings: string[];
  explanation_source: "llm_inference" | "deterministic_fallback";
  llm_model_used: string | null;
  llm_elapsed_ms: number;
}

async function evaluateWithLlm(params: {
  predictionType: "category" | "expense_forecast" | "anomaly";
  nnOutput: Record<string, unknown>;
  validation: ValidationResult;
  profile: ReturnType<typeof buildUserSpendingProfile>;
}): Promise<LlmEvalResult> {
  const llmStart = Date.now();
  const openRouterKey = (Deno.env.get("OPENROUTER_API_KEY") ?? "").trim();
  const aiModel = Deno.env.get("AI_MODEL") ?? DEFAULT_LLM_MODEL;

  if (!openRouterKey) {
    return {
      ...buildDeterministicFallbackExplanation(params.validation),
      explanation_source: "deterministic_fallback",
      llm_model_used: null,
      llm_elapsed_ms: Date.now() - llmStart,
    };
  }

  const messages = buildLlmEvaluationMessages(params);
  for (let attempt = 0; attempt < 2; attempt++) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 20_000);
    try {
      const res = await fetch(OPENROUTER_URL, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${openRouterKey}`,
          "Content-Type": "application/json",
          "HTTP-Referer": "https://budgetbuddy.app",
          "X-Title": "Budget Buddy Hybrid AI",
        },
        body: JSON.stringify({
          model: aiModel,
          models: [aiModel, DEFAULT_LLM_MODEL],
          route: "fallback",
          messages,
          max_tokens: 220,
          temperature: 0.1,
        }),
        signal: controller.signal,
      });

      if (!res.ok) {
        if ((res.status === 502 || res.status === 504) && attempt === 0) {
          continue;
        }
        console.warn(
          `[ai-orchestrator] stage=llm_evaluation upstream_status=${res.status} fallback=true`
        );
        return {
          ...buildDeterministicFallbackExplanation(params.validation),
          explanation_source: "deterministic_fallback",
          llm_model_used: null,
          llm_elapsed_ms: Date.now() - llmStart,
        };
      }

      const json = await res.json();
      const modelUsed =
        typeof json?.model === "string" ? json.model : aiModel;
      const content = String(json?.choices?.[0]?.message?.content ?? "");
      if (json?.usage?.total_tokens) {
        console.log(
          `[ai-orchestrator] llm_model=${modelUsed} tokens=${json.usage.total_tokens}`
        );
      }
      const parsed = parseLlmEvaluationResponse(content, params.validation);
      const usedFallback =
        parsed.ai_explanation ===
        buildDeterministicFallbackExplanation(params.validation).ai_explanation;
      return {
        ...parsed,
        explanation_source: usedFallback
          ? "deterministic_fallback"
          : "llm_inference",
        llm_model_used: modelUsed,
        llm_elapsed_ms: Date.now() - llmStart,
      };
    } catch {
      if (attempt === 0) continue;
      return {
        ...buildDeterministicFallbackExplanation(params.validation),
        explanation_source: "deterministic_fallback",
        llm_model_used: null,
        llm_elapsed_ms: Date.now() - llmStart,
      };
    } finally {
      clearTimeout(timeoutId);
    }
  }

  return {
    ...buildDeterministicFallbackExplanation(params.validation),
    explanation_source: "deterministic_fallback",
    llm_model_used: null,
    llm_elapsed_ms: Date.now() - llmStart,
  };
}

serve(async (req: Request): Promise<Response> => {
  const startedAt = Date.now();
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse(
      { error: "Method not allowed", failing_stage: "request_validation" },
      405
    );
  }

  try {
    // 1. Validate Supabase JWT
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return jsonResponse(
        {
          error: "Unauthorized: missing Authorization header",
          failing_stage: "supabase_auth",
          elapsed_ms: Date.now() - startedAt,
        },
        401
      );
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
      auth: { persistSession: false },
    });

    const token = authHeader.replace(/^Bearer\s+/i, "");
    const { data: userData, error: userError } = await supabase.auth.getUser(token);
    if (userError || !userData?.user) {
      console.warn(
        `[ai-orchestrator] stage=supabase_auth status=401 elapsed_ms=${Date.now() - startedAt}`
      );
      return jsonResponse(
        {
          error: "Unauthorized: invalid or expired Supabase session",
          failing_stage: "supabase_auth",
          elapsed_ms: Date.now() - startedAt,
        },
        401
      );
    }
    const userId = userData.user.id;

    let body: Record<string, unknown>;
    try {
      body = await req.json();
    } catch {
      return jsonResponse({ error: "Invalid JSON body" }, 400);
    }

    const action = typeof body.action === "string" ? body.action : "hybrid_predict";

    // ── ACTION: submit_feedback ──
    if (action === "submit_feedback") {
      const feedbackType = String(body.feedback_type ?? "").trim();
      const correctedLabel = String(body.corrected_label ?? "").trim();
      if (!feedbackType || !correctedLabel) {
        return jsonResponse(
          { error: "feedback_type and corrected_label are required" },
          400
        );
      }

      const { data: inserted, error: fbErr } = await supabase
        .from("ml_feedback")
        .insert({
          user_id: userId,
          prediction_log_id: body.prediction_log_id ?? null,
          transaction_id: body.transaction_id ?? null,
          feedback_type: feedbackType,
          predicted_label: body.predicted_label ?? null,
          corrected_label: correctedLabel,
          amount: typeof body.amount === "number" ? body.amount : null,
          location: typeof body.location === "string" ? body.location.slice(0, 120) : null,
          notes: typeof body.notes === "string" ? body.notes.slice(0, 250) : null,
          is_validated: true,
        })
        .select("id")
        .single();

      if (fbErr) {
        return jsonResponse({ error: fbErr.message }, 400);
      }
      return jsonResponse({ success: true, feedback_id: inserted?.id });
    }

    // ── ACTION: get_monitoring_metrics ──
    if (action === "get_monitoring_metrics") {
      const [logsRes, fbRes, versionsRes, eventsRes] = await Promise.all([
        supabase
          .from("ml_prediction_logs")
          .select("prediction_type, validation_status, model_version, created_at")
          .eq("user_id", userId)
          .order("created_at", { ascending: false })
          .limit(100),
        supabase
          .from("ml_feedback")
          .select("feedback_type, predicted_label, corrected_label, created_at")
          .eq("user_id", userId)
          .order("created_at", { ascending: false })
          .limit(100),
        supabase
          .from("ml_model_versions")
          .select("model_name, version, metrics, status, is_active, promoted_at")
          .order("created_at", { ascending: false })
          .limit(20),
        supabase
          .from("ml_training_events")
          .select("model_name, candidate_version, baseline_version, sample_count, decision, reason, created_at")
          .order("created_at", { ascending: false })
          .limit(10),
      ]);

      const logs = logsRes.data ?? [];
      const feedback = fbRes.data ?? [];
      const totalPredictions = logs.length;
      const consistentCount = logs.filter((l: any) => l.validation_status === "consistent").length;
      const inconsistentCount = logs.filter((l: any) => l.validation_status === "inconsistent").length;

      const catFeedback = feedback.filter(
        (f: any) => f.feedback_type === "category_correction" || f.feedback_type === "category_confirmation"
      );
      const correctionsCount = feedback.filter(
        (f: any) => f.feedback_type === "category_correction"
      ).length;
      const correctionRatePct =
        catFeedback.length > 0
          ? Math.round((correctionsCount / catFeedback.length) * 1000) / 10
          : null;

      return jsonResponse({
        success: true,
        total_predictions: totalPredictions,
        consistent_predictions: consistentCount,
        inconsistent_predictions: inconsistentCount,
        total_feedback_events: feedback.length,
        category_correction_rate_pct: correctionRatePct,
        model_versions: versionsRes.data ?? [],
        training_events: eventsRes.data ?? [],
      });
    }

    // ── ACTION: hybrid_predict ──
    const endpoint = typeof body.endpoint === "string" ? body.endpoint.trim() : "";
    const payload = (body.payload as Record<string, unknown>) ?? {};
    const skipLlm = body.skip_llm === true;

    const selectedKey = selectApiKey();

    if (!selectedKey) {
      return jsonResponse(
        {
          error:
            "ML_API_KEY (or RENDER_API_KEY) is not configured on the server proxy.",
          failing_stage: "config",
          elapsed_ms: Date.now() - startedAt,
        },
        503
      );
    }

    if (
      endpoint !== "/predict/category" &&
      endpoint !== "/predict/forecast" &&
      endpoint !== "/predict/anomaly"
    ) {
      return jsonResponse(
        { error: "Unsupported ML endpoint", failing_stage: "request_validation" },
        400
      );
    }

    // Call Render Neural Network + fetch user's real Supabase financial data in parallel
    const [nnRes, txRes, budgetsRes, goalsRes, loansRes, invRes, catRes, modelVerRes] =
      await Promise.all([
        callRenderEndpoint(endpoint, payload, selectedKey),
        supabase
          .from("transactions")
          .select("id, type, amount, note, transaction_date, categories(name)")
          .eq("user_id", userId)
          .order("transaction_date", { ascending: false })
          .limit(200),
        supabase.from("budgets").select("amount, category_id").eq("user_id", userId),
        supabase
          .from("savings_goals")
          .select("target_amount, current_amount")
          .eq("user_id", userId),
        supabase
          .from("loans")
          .select("principal, interest_rate, emi_amount, tenure_months, start_date, status")
          .eq("user_id", userId),
        supabase
          .from("investments")
          .select("invested_amount, current_value")
          .eq("user_id", userId),
        supabase
          .from("categories")
          .select("name")
          .or(`user_id.eq.${userId},user_id.is.null`),
        supabase
          .from("ml_model_versions")
          .select("model_name, version")
          .eq("is_active", true),
      ]);

    if (!nnRes.ok) {
      const isUpstreamAuth = nnRes.status === 401 || nnRes.status === 403;
      const failingStage = isUpstreamAuth ? "render_auth" : "render_upstream";
      console.warn(
        `[ai-orchestrator] endpoint=${endpoint} stage=${failingStage} key_source=${nnRes.keySource} upstream_status=${nnRes.status} render_elapsed_ms=${nnRes.elapsedMs}`
      );
      // NEVER forward upstream Render 401/403 as HTTP 401/403 so Flutter does not treat it as an expired Supabase session.
      const clientStatus = isUpstreamAuth
        ? 502
        : nnRes.status >= 500
        ? 502
        : nnRes.status;
      return jsonResponse(
        {
          error: isUpstreamAuth
            ? `ML backend rejected server API key (Render HTTP ${nnRes.status}). Verify ML_API_KEY/RENDER_API_KEY in Supabase Secrets matches Render.`
            : `ML backend returned HTTP ${nnRes.status}`,
          failing_stage: failingStage,
          upstream_status: nnRes.status,
          key_source: nnRes.keySource,
          render_elapsed_ms: nnRes.elapsedMs,
          elapsed_ms: Date.now() - startedAt,
          details: nnRes.data,
        },
        clientStatus
      );
    }

    const transactions = txRes.data ?? [];
    const snapshot = computeFinancialSnapshot({
      transactions,
      budgets: budgetsRes.data ?? [],
      goals: goalsRes.data ?? [],
      loans: loansRes.data ?? [],
      investments: invRes.data ?? [],
    });
    const profile = buildUserSpendingProfile(transactions, snapshot);
    const knownCategories = (catRes.data ?? []).map((c: any) => String(c.name ?? ""));

    let predictionType: "category" | "expense_forecast" | "anomaly" = "category";
    let predictionValue: unknown = null;
    let nnConfidence: number | null = null;
    let validation: ValidationResult;
    let modelNameKey = "category_classifier";

    if (endpoint === "/predict/category") {
      predictionType = "category";
      modelNameKey = "category_classifier";
      const cat =
        (nnRes.data.predicted_category as string) ??
        (nnRes.data.category as string) ??
        (nnRes.data.prediction as string) ??
        "Other";
      predictionValue = cat;
      nnConfidence =
        typeof nnRes.data.confidence === "number" ? nnRes.data.confidence : null;
      validation = validateCategoryPrediction({
        predictedCategory: cat,
        amount: Number(payload.amount ?? 0),
        knownCategories,
        snapshot,
      });
    } else if (endpoint === "/predict/forecast") {
      predictionType = "expense_forecast";
      modelNameKey = "expense_forecaster";
      const val = Number(
        nnRes.data.predicted_expenditure ??
          nnRes.data.predicted_expense ??
          nnRes.data.predicted_amount ??
          nnRes.data.forecast ??
          nnRes.data.prediction ??
          0
      );
      predictionValue = val;
      nnConfidence =
        typeof nnRes.data.confidence === "number" ? nnRes.data.confidence : null;
      const lagHistory = Array.isArray(payload.lag_history)
        ? (payload.lag_history as number[])
        : snapshot.historical_monthly_expenses;
      validation = validateForecastPrediction({
        predictedValue: val,
        lagHistory,
        snapshot,
      });
    } else {
      predictionType = "anomaly";
      modelNameKey = "anomaly_detector";
      const isAnom =
        nnRes.data.is_anomaly === true ||
        nnRes.data.anomaly === true ||
        nnRes.data.prediction === -1;
      predictionValue = isAnom;
      nnConfidence =
        typeof nnRes.data.anomaly_score === "number"
          ? nnRes.data.anomaly_score
          : typeof nnRes.data.score === "number"
          ? nnRes.data.score
          : null;
      validation = validateAnomalyPrediction({
        isAnomaly: isAnom,
        amount: Number(payload.amount ?? 0),
        transactions,
        snapshot,
      });
    }

    // Active model version from registry
    const activeVersion =
      (modelVerRes.data ?? []).find((m: any) => m.model_name === modelNameKey)
        ?.version ?? "current";

    // LLM Consistency Evaluation (skip optional LLM call for batch anomaly checks if requested)
    const llmEval: LlmEvalResult = skipLlm
      ? {
          ...buildDeterministicFallbackExplanation(validation),
          explanation_source: "deterministic_fallback",
          llm_model_used: null,
          llm_elapsed_ms: 0,
        }
      : await evaluateWithLlm({
          predictionType,
          nnOutput: nnRes.data,
          validation,
          profile,
        });

    const warnings = Array.from(
      new Set([...validation.discrepancies, ...llmEval.warnings])
    );

    // Log prediction & update user profile asynchronously (best effort)
    let predictionLogId: string | null = null;
    try {
      const { data: logRow } = await supabase
        .from("ml_prediction_logs")
        .insert({
          user_id: userId,
          prediction_type: predictionType,
          input_payload: payload,
          nn_output: nnRes.data,
          validation_status: validation.status,
          validation_details: {
            checks_passed: validation.checks_passed,
            discrepancies: validation.discrepancies,
          },
          ai_explanation: llmEval.ai_explanation,
          model_version: activeVersion,
        })
        .select("id")
        .single();
      predictionLogId = logRow?.id ?? null;

      await supabase.from("ml_user_profiles").upsert(
        {
          user_id: userId,
          top_categories: profile.top_categories,
          avg_monthly_spending: profile.avg_monthly_spending,
          food_spending_trend: profile.food_spending_trend,
          shopping_frequency: profile.shopping_frequency,
          recurring_payments: profile.recurring_payments,
          savings_rate: profile.savings_rate,
          updated_at: new Date().toISOString(),
        },
        { onConflict: "user_id" }
      );
    } catch (logErr) {
      console.warn("[ai-orchestrator] Non-fatal logging error:", logErr);
    }

    return jsonResponse({
      success: true,
      prediction_log_id: predictionLogId,
      prediction: {
        type: predictionType,
        value: predictionValue,
        raw: nnRes.data,
      },
      validation: {
        status: validation.status,
        checks_passed: validation.checks_passed,
        discrepancies: validation.discrepancies,
        financial_snapshot: validation.financial_snapshot,
      },
      ai_explanation: llmEval.ai_explanation,
      confidence: nnConfidence,
      warnings,
      model_version: activeVersion,
      meta: {
        prediction_source: "render_model_inference",
        explanation_source: skipLlm ? "skipped" : llmEval.explanation_source,
        llm_model_used: llmEval.llm_model_used,
        key_source: nnRes.keySource,
        render_elapsed_ms: nnRes.elapsedMs,
        llm_elapsed_ms: llmEval.llm_elapsed_ms,
        total_elapsed_ms: Date.now() - startedAt,
      },
    });
  } catch (err: unknown) {
    const isAbort = err instanceof DOMException && err.name === "AbortError";
    if (isAbort) {
      console.warn(
        `[ai-orchestrator] stage=render_timeout elapsed_ms=${Date.now() - startedAt}`
      );
      return jsonResponse(
        {
          error: "AI orchestrator timed out (cold start). Please retry.",
          failing_stage: "render_timeout",
          elapsed_ms: Date.now() - startedAt,
        },
        504
      );
    }
    const msg = err instanceof Error ? err.message : String(err);
    console.error(
      `[ai-orchestrator] stage=internal elapsed_ms=${Date.now() - startedAt} err=${msg}`
    );
    return jsonResponse(
      {
        error: "Hybrid AI service temporarily unavailable",
        failing_stage: "internal",
        elapsed_ms: Date.now() - startedAt,
      },
      502
    );
  }
});
