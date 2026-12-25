import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const RENDER_BASE_URL = "https://budget-buddy-neural-network.onrender.com";
const ALLOWED_ENDPOINTS = new Set([
  "/health",
  "/predict/category",
  "/predict/forecast",
  "/predict/anomaly",
]);

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const JSON_HEADERS = { ...CORS_HEADERS, "Content-Type": "application/json" };

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: JSON_HEADERS,
  });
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
    // 1. Authenticate caller via Supabase JWT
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
        `[ml-proxy] stage=supabase_auth status=401 elapsed_ms=${Date.now() - startedAt}`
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

    // 2. Parse proxy request
    let body: { endpoint?: unknown; payload?: unknown };
    try {
      body = await req.json();
    } catch {
      return jsonResponse(
        { error: "Invalid JSON body", failing_stage: "request_validation" },
        400
      );
    }

    const endpoint = typeof body.endpoint === "string" ? body.endpoint.trim() : "";
    if (!ALLOWED_ENDPOINTS.has(endpoint)) {
      return jsonResponse(
        { error: "Unsupported ML endpoint", failing_stage: "request_validation" },
        400
      );
    }

    // 3. Read ML API Key from Supabase Secrets (never exposed to Flutter; no multi-key retries on 401/403)
    const selectedKey = selectApiKey();
    if (endpoint !== "/health" && !selectedKey) {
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

    // 4. Forward request once to Render FastAPI backend with 45s cold-start timeout
    const isHealth = endpoint === "/health";
    const targetUrl = `${RENDER_BASE_URL}${endpoint}`;
    const usedKeySource = isHealth ? "none" : (selectedKey?.source ?? "none");
    const apiKeyValue = isHealth ? "" : (selectedKey?.value ?? "");

    const renderStart = Date.now();
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 45_000);
    let upstreamRes: Response;
    try {
      upstreamRes = await fetch(targetUrl, {
        method: isHealth ? "GET" : "POST",
        headers: {
          "Content-Type": "application/json",
          ...(apiKeyValue ? { "X-API-Key": apiKeyValue } : {}),
        },
        body: isHealth ? undefined : JSON.stringify(body.payload ?? {}),
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timeoutId);
    }

    const renderElapsedMs = Date.now() - renderStart;
    const text = await upstreamRes.text();
    let parsed: unknown = null;
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = { raw: text.slice(0, 300) };
    }

    if (!upstreamRes.ok) {
      const isUpstreamAuth =
        upstreamRes.status === 401 || upstreamRes.status === 403;
      const failingStage = isUpstreamAuth ? "render_auth" : "render_upstream";
      console.warn(
        `[ml-proxy] endpoint=${endpoint} stage=${failingStage} key_source=${usedKeySource} upstream_status=${upstreamRes.status} render_elapsed_ms=${renderElapsedMs}`
      );
      // NEVER forward upstream Render 401/403 as HTTP 401/403 so Flutter does not mistake it for an expired user session.
      const clientStatus = isUpstreamAuth
        ? 502
        : upstreamRes.status >= 500
        ? 502
        : upstreamRes.status;
      return jsonResponse(
        {
          error: isUpstreamAuth
            ? `ML backend rejected server API key (Render HTTP ${upstreamRes.status}). Verify ML_API_KEY/RENDER_API_KEY in Supabase Secrets matches Render.`
            : `ML backend returned HTTP ${upstreamRes.status}`,
          failing_stage: failingStage,
          upstream_status: upstreamRes.status,
          key_source: usedKeySource,
          render_elapsed_ms: renderElapsedMs,
          elapsed_ms: Date.now() - startedAt,
          details: parsed,
        },
        clientStatus
      );
    }

    console.log(
      `[ml-proxy] endpoint=${endpoint} status=200 key_source=${usedKeySource} render_elapsed_ms=${renderElapsedMs}`
    );
    return jsonResponse(parsed, 200);
  } catch (err: unknown) {
    const isAbort = err instanceof DOMException && err.name === "AbortError";
    if (isAbort) {
      console.warn(
        `[ml-proxy] stage=render_timeout elapsed_ms=${Date.now() - startedAt}`
      );
      return jsonResponse(
        {
          error:
            "ML backend timed out (cold start in progress). Please retry.",
          failing_stage: "render_timeout",
          elapsed_ms: Date.now() - startedAt,
        },
        504
      );
    }
    const msg = err instanceof Error ? err.message : String(err);
    console.error(
      `[ml-proxy] stage=render_network elapsed_ms=${Date.now() - startedAt} err=${msg}`
    );
    return jsonResponse(
      {
        error: "ML service temporarily unavailable",
        failing_stage: "render_network",
        elapsed_ms: Date.now() - startedAt,
      },
      502
    );
  }
});
