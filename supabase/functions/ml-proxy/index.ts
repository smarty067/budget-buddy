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

serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  try {
    // 1. Authenticate caller via Supabase JWT
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return jsonResponse({ error: "Unauthorized" }, 401);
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
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    // 2. Parse proxy request
    let body: { endpoint?: unknown; payload?: unknown };
    try {
      body = await req.json();
    } catch {
      return jsonResponse({ error: "Invalid JSON body" }, 400);
    }

    const endpoint = typeof body.endpoint === "string" ? body.endpoint.trim() : "";
    if (!ALLOWED_ENDPOINTS.has(endpoint)) {
      return jsonResponse({ error: "Unsupported ML endpoint" }, 400);
    }

    // 3. Read ML API Key from Supabase Secrets (never exposed to Flutter)
    const mlApiKey = (
      Deno.env.get("ML_API_KEY") ??
      Deno.env.get("NEURAL_NETWORK_API_KEY") ??
      ""
    ).trim();

    if (endpoint !== "/health" && !mlApiKey) {
      return jsonResponse(
        {
          error:
            "ML_API_KEY is not configured on the server proxy. Set it in Supabase Secrets.",
        },
        503
      );
    }

    // 4. Forward request to Render FastAPI backend with 45s cold-start timeout
    const isHealth = endpoint === "/health";
    const targetUrl = `${RENDER_BASE_URL}${endpoint}`;
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 45_000);

    let upstreamRes: Response;
    try {
      upstreamRes = await fetch(targetUrl, {
        method: isHealth ? "GET" : "POST",
        headers: {
          "Content-Type": "application/json",
          ...(mlApiKey ? { "X-API-Key": mlApiKey } : {}),
        },
        body: isHealth ? undefined : JSON.stringify(body.payload ?? {}),
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timeoutId);
    }

    const text = await upstreamRes.text();
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = { raw: text.slice(0, 500) };
    }

    if (!upstreamRes.ok) {
      return jsonResponse(
        {
          error: `ML backend returned HTTP ${upstreamRes.status}`,
          status: upstreamRes.status,
          details: parsed,
        },
        upstreamRes.status >= 500 ? 502 : upstreamRes.status
      );
    }

    return jsonResponse(parsed, 200);
  } catch (err: unknown) {
    const isAbort = err instanceof DOMException && err.name === "AbortError";
    if (isAbort) {
      return jsonResponse(
        { error: "ML backend timed out (cold start in progress). Please retry." },
        504
      );
    }
    const msg = err instanceof Error ? err.message : String(err);
    console.error("[ml-proxy] Error:", msg);
    return jsonResponse({ error: "ML service temporarily unavailable" }, 502);
  }
});
