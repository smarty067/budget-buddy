import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../app/constants/app_constants.dart';
import '../core/models/ml_predictions.dart';
import '../core/supabase_client.dart';

/// Centralized client for the Budget Buddy FastAPI Neural Network backend
/// deployed on Render (`https://budget-buddy-neural-network.onrender.com`).
///
/// Security:
/// - Public `/health` is called directly over HTTPS.
/// - Authenticated ML endpoints (`/predict/category`, `/predict/forecast`,
///   `/predict/anomaly`) are routed through the `ml-proxy` Supabase Edge Function
///   so the backend `X-API-Key` secret is never exposed in Flutter client code.
///
/// Reliability:
/// - 45-second timeout + automatic single retry for Render free-tier cold starts.
/// - In-memory TTL cache + in-flight request deduplication.
class NeuralNetworkService {
  NeuralNetworkService._();

  static const Duration _cacheTtl = Duration(minutes: 5);

  static final Map<String, _CacheEntry<CategoryPrediction>> _categoryCache = {};
  static final Map<String, _CacheEntry<ForecastPrediction>> _forecastCache = {};
  static final Map<String, _CacheEntry<AnomalyPrediction>> _anomalyCache = {};
  static final Map<String, Future<dynamic>> _inFlight = {};

  /// Clears in-memory prediction caches (e.g., on sign-out or manual refresh).
  static void clearCache() {
    _categoryCache.clear();
    _forecastCache.clear();
    _anomalyCache.clear();
  }

  /// Checks Render backend health (`GET /health`).
  /// Optionally accepts a custom [httpClient] for testing.
  static Future<MlHealthStatus> checkHealth({http.Client? httpClient}) async {
    final client = httpClient ?? http.Client();
    final shouldClose = httpClient == null;
    try {
      final uri = Uri.parse('${AppConstants.neuralNetworkBaseUrl}/health');
      final response = await _withRetry(
        () => client.get(uri).timeout(AppConstants.mlRequestTimeout),
      );

      if (response.statusCode != 200) {
        throw NeuralNetworkException(
          'ML backend returned HTTP ${response.statusCode}',
          code: 'http_${response.statusCode}',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const NeuralNetworkException(
          'Invalid health response format from ML backend',
          code: 'invalid_json',
        );
      }
      return MlHealthStatus.fromJson(decoded);
    } on NeuralNetworkException {
      rethrow;
    } on TimeoutException {
      throw const NeuralNetworkException(
        'AI engine is waking up (timeout). Please try again in a moment.',
        code: 'timeout',
      );
    } on SocketException {
      throw const NeuralNetworkException(
        'No internet connection. Unable to reach AI engine.',
        code: 'offline',
      );
    } catch (e) {
      debugPrint('[NeuralNetworkService] checkHealth error: $e');
      throw const NeuralNetworkException(
        'Unable to reach AI engine right now.',
        code: 'unknown',
      );
    } finally {
      if (shouldClose) client.close();
    }
  }

  /// Predicts the expense category via `POST /predict/category`.
  static Future<CategoryPrediction> predictCategory({
    required double amount,
    required String transactionType,
    required String location,
  }) async {
    final normalizedLocation = location.trim();
    if (amount <= 0 || normalizedLocation.isEmpty) {
      throw const NeuralNetworkException(
        'Enter an amount and note/merchant to predict category.',
        code: 'validation',
      );
    }

    final cacheKey =
        '${transactionType.toLowerCase()}|${amount.toStringAsFixed(2)}|${normalizedLocation.toLowerCase()}';
    final cached = _getCached(_categoryCache, cacheKey);
    if (cached != null) return cached;

    return _dedupe<CategoryPrediction>('cat:$cacheKey', () async {
      final data = await _invokeProxy(
        endpoint: '/predict/category',
        payload: {
          'amount': amount,
          'transaction_type': transactionType,
          'location': normalizedLocation,
        },
      );
      final result = CategoryPrediction.fromJson(data);
      _categoryCache[cacheKey] = _CacheEntry(result);
      return result;
    });
  }

  /// Forecasts upcoming monthly expenditure via `POST /predict/forecast`.
  static Future<ForecastPrediction> predictForecast({
    required List<double> lagHistory,
  }) async {
    if (lagHistory.isEmpty) {
      throw const NeuralNetworkException(
        'Not enough historical spending data to generate a forecast.',
        code: 'validation',
      );
    }

    final cacheKey = lagHistory.map((v) => v.toStringAsFixed(0)).join(',');
    final cached = _getCached(_forecastCache, cacheKey);
    if (cached != null) return cached;

    return _dedupe<ForecastPrediction>('forecast:$cacheKey', () async {
      final data = await _invokeProxy(
        endpoint: '/predict/forecast',
        payload: {'lag_history': lagHistory},
      );
      final result = ForecastPrediction.fromJson(data);
      _forecastCache[cacheKey] = _CacheEntry(result);
      return result;
    });
  }

  /// Detects unusual spending patterns via `POST /predict/anomaly`.
  static Future<AnomalyPrediction> detectAnomaly({
    required double amount,
    required String transactionType,
    required String location,
  }) async {
    final normalizedLocation =
        location.trim().isEmpty ? 'General' : location.trim();
    if (amount <= 0) {
      throw const NeuralNetworkException(
        'Transaction amount must be positive for anomaly analysis.',
        code: 'validation',
      );
    }

    final cacheKey =
        '${transactionType.toLowerCase()}|${amount.toStringAsFixed(2)}|${normalizedLocation.toLowerCase()}';
    final cached = _getCached(_anomalyCache, cacheKey);
    if (cached != null) return cached;

    return _dedupe<AnomalyPrediction>('anom:$cacheKey', () async {
      final data = await _invokeProxy(
        endpoint: '/predict/anomaly',
        payload: {
          'amount': amount,
          'transaction_type': transactionType,
          'location': normalizedLocation,
        },
      );
      final result = AnomalyPrediction.fromJson(data);
      _anomalyCache[cacheKey] = _CacheEntry(result);
      return result;
    });
  }

  /// Invokes the Hybrid AI Orchestration Layer (`ai-orchestrator`) which
  /// coordinates Neural Network predictions, deterministic financial validation,
  /// and LLM consistency evaluation.
  static Future<HybridAiResponse> predictHybrid({
    required String endpoint,
    required Map<String, dynamic> payload,
    bool skipLlm = false,
  }) async {
    final data = await _invokeFunction(
      functionName: AppConstants.aiOrchestratorFunctionName,
      body: {
        'action': 'hybrid_predict',
        'endpoint': endpoint,
        'payload': payload,
        'skip_llm': skipLlm,
      },
    );
    return HybridAiResponse.fromJson(data);
  }

  /// Submits user feedback / category correction / anomaly review for
  /// continuous learning (`ml_feedback` table).
  static Future<void> submitFeedback({
    required String feedbackType,
    String? predictedLabel,
    required String correctedLabel,
    String? predictionLogId,
    String? transactionId,
    double? amount,
    String? location,
    String? notes,
  }) async {
    if (SupabaseClientHelper.currentUser == null) return;
    try {
      await _invokeFunction(
        functionName: AppConstants.aiOrchestratorFunctionName,
        body: {
          'action': 'submit_feedback',
          'feedback_type': feedbackType,
          'predicted_label': predictedLabel,
          'corrected_label': correctedLabel,
          'prediction_log_id': predictionLogId,
          'transaction_id': transactionId,
          'amount': amount,
          'location': location,
          'notes': notes,
        },
      );
    } catch (e) {
      debugPrint('[NeuralNetworkService] Non-fatal feedback submit error: $e');
    }
  }

  /// Fetches model monitoring & versioning metrics for the developer view.
  static Future<MlMonitoringMetrics> getMonitoringMetrics() async {
    final data = await _invokeFunction(
      functionName: AppConstants.aiOrchestratorFunctionName,
      body: {'action': 'get_monitoring_metrics'},
    );
    return MlMonitoringMetrics.fromJson(data);
  }

  // ── Internal Proxy & Reliability Helpers ──

  static Future<Map<String, dynamic>> _invokeProxy({
    required String endpoint,
    required Map<String, dynamic> payload,
  }) async {
    return _invokeFunction(
      functionName: AppConstants.mlProxyFunctionName,
      body: {
        'endpoint': endpoint,
        'payload': payload,
      },
    );
  }

  static Future<Map<String, dynamic>> _invokeFunction({
    required String functionName,
    required Map<String, dynamic> body,
    bool retriedAuth = false,
  }) async {
    final user = SupabaseClientHelper.currentUser;
    if (user == null) {
      throw const NeuralNetworkException(
        'Sign in to use cloud AI predictions.',
        code: 'auth_required',
        failingStage: 'supabase_auth',
      );
    }

    // Proactively refresh an expired Supabase JWT without ever signing out on failure.
    final session = SupabaseClientHelper.client.auth.currentSession;
    if (session != null && session.isExpired) {
      try {
        await SupabaseClientHelper.client.auth
            .refreshSession()
            .timeout(const Duration(seconds: 15));
      } on TimeoutException {
        throw const NeuralNetworkException(
          'Session refresh timed out. You are still signed in; please retry.',
          code: 'timeout',
          failingStage: 'supabase_auth_refresh',
        );
      } on SocketException {
        throw const NeuralNetworkException(
          'Unable to reach authentication service. Check your connection and retry.',
          code: 'offline',
          failingStage: 'supabase_auth_refresh',
        );
      } catch (_) {
        // Keep the user signed in; let the call proceed or fail explicitly below.
      }
    }

    final sw = Stopwatch()..start();
    try {
      final response = await _withRetry(
        () => SupabaseClientHelper.client.functions
            .invoke(functionName, body: body)
            .timeout(AppConstants.mlRequestTimeout),
      );
      sw.stop();

      final data = response.data;
      if (data is Map<String, dynamic>) {
        if (data['error'] is String) {
          throw NeuralNetworkException(
            data['error'] as String,
            code: 'server_error',
            failingStage: data['failing_stage'] as String? ?? functionName,
            httpStatus: response.status,
            elapsedMs: sw.elapsedMilliseconds,
          );
        }
        return data;
      }

      throw NeuralNetworkException(
        'Unexpected response format from AI service.',
        code: 'invalid_json',
        failingStage: functionName,
        httpStatus: response.status,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on NeuralNetworkException {
      rethrow;
    } on FunctionException catch (e) {
      sw.stop();
      final status = e.status;
      final detailMap = e.details is Map<String, dynamic>
          ? e.details as Map<String, dynamic>
          : null;
      final detail = _extractError(e.details);
      final stage = detailMap?['failing_stage'] as String? ?? functionName;
      final upstreamStatus = (detailMap?['upstream_status'] as num?)?.toInt();

      // Safe diagnostic log (no tokens, keys, or personal data).
      debugPrint(
        '[NeuralNetworkService] fn=$functionName stage=$stage status=$status upstream=$upstreamStatus elapsed_ms=${sw.elapsedMilliseconds}',
      );

      if (stage == 'render_auth' ||
          (status == 502 && (upstreamStatus == 401 || upstreamStatus == 403))) {
        throw NeuralNetworkException(
          'AI prediction backend rejected server API key (Render HTTP ${upstreamStatus ?? 401}). Your account is still signed in.',
          code: 'render_auth',
          failingStage: 'render_auth',
          httpStatus: upstreamStatus ?? status,
          elapsedMs: sw.elapsedMilliseconds,
        );
      }

      if (status == 401) {
        // Attempt a single transparent session refresh if not yet retried.
        if (!retriedAuth) {
          try {
            final refreshed = await SupabaseClientHelper.client.auth
                .refreshSession()
                .timeout(const Duration(seconds: 15));
            if (refreshed.session != null) {
              return await _invokeFunction(
                functionName: functionName,
                body: body,
                retriedAuth: true,
              );
            }
          } catch (_) {
            // Never sign the user out on refresh failure.
          }
        }
        throw NeuralNetworkException(
          detail ??
              'Supabase session could not be verified (HTTP 401). Please retry or sign in again if needed.',
          code: 'unauthorized',
          failingStage: 'supabase_auth',
          httpStatus: 401,
          elapsedMs: sw.elapsedMilliseconds,
        );
      } else if (status == 503) {
        throw NeuralNetworkException(
          detail ?? 'ML backend secret is not configured on the server.',
          code: 'not_configured',
          failingStage: stage,
          httpStatus: 503,
          elapsedMs: sw.elapsedMilliseconds,
        );
      } else if (status == 504) {
        throw NeuralNetworkException(
          detail ??
              'AI engine is waking up (timeout after ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s). Please retry.',
          code: 'timeout',
          failingStage: stage,
          httpStatus: 504,
          elapsedMs: sw.elapsedMilliseconds,
        );
      } else if (status == 422 || status == 400) {
        throw NeuralNetworkException(
          detail ?? 'Invalid transaction input for AI model.',
          code: 'validation',
          failingStage: stage,
          httpStatus: status,
          elapsedMs: sw.elapsedMilliseconds,
        );
      }
      throw NeuralNetworkException(
        detail ?? 'AI prediction service unavailable (HTTP $status).',
        code: 'http_$status',
        failingStage: stage,
        httpStatus: status,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on TimeoutException {
      sw.stop();
      throw NeuralNetworkException(
        'AI engine timed out after ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s (cold start). You are still signed in; please retry.',
        code: 'timeout',
        failingStage: functionName,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on SocketException {
      sw.stop();
      throw NeuralNetworkException(
        'Unable to connect to AI prediction service right now. Check your internet and tap Retry.',
        code: 'offline',
        failingStage: functionName,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on http.ClientException {
      sw.stop();
      throw NeuralNetworkException(
        'Connection interrupted while reaching AI service. Tap Retry to try again.',
        code: 'offline',
        failingStage: functionName,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      if (e is NeuralNetworkException) rethrow;
      debugPrint(
        '[NeuralNetworkService] fn=$functionName stage=client_error elapsed_ms=${sw.elapsedMilliseconds} err=${e.runtimeType}',
      );
      throw NeuralNetworkException(
        'AI prediction failed (stage: $functionName). You can continue manually.',
        code: 'unknown',
        failingStage: functionName,
        elapsedMs: sw.elapsedMilliseconds,
      );
    }
  }

  /// Returns true when [e] represents an upstream 401/403 credential failure
  /// that must NOT be automatically retried.
  static bool isNonRetryableUpstreamAuth(FunctionException e) {
    final status = e.status;
    if (status == 401 || status == 403) return true;
    final details = e.details;
    if (details is Map) {
      final stage = details['failing_stage'];
      final upstream = details['upstream_status'];
      if (stage == 'render_auth' || upstream == 401 || upstream == 403) {
        return true;
      }
    }
    return false;
  }

  static Future<T> _withRetry<T>(Future<T> Function() fn) async {
    return withRetry(fn);
  }

  /// Retries once on transient cold-start timeouts or non-auth 502/504 errors.
  /// Never retries 4xx or upstream 401/403 credential errors.
  @visibleForTesting
  static Future<T> withRetry<T>(
    Future<T> Function() fn, {
    Duration delay = const Duration(seconds: 2),
  }) async {
    try {
      return await fn();
    } on TimeoutException {
      // Single retry for Render free-tier cold-start delays
      await Future<void>.delayed(delay);
      return await fn();
    } on SocketException {
      await Future<void>.delayed(delay);
      return await fn();
    } on FunctionException catch (e) {
      if (isNonRetryableUpstreamAuth(e)) {
        rethrow;
      }
      if (e.status == 502 || e.status == 504) {
        await Future<void>.delayed(delay);
        return await fn();
      }
      rethrow;
    }
  }

  static Future<T> _dedupe<T>(
    String key,
    Future<T> Function() factory,
  ) {
    final existing = _inFlight[key];
    if (existing != null) {
      return existing as Future<T>;
    }
    final future = factory().whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  static T? _getCached<T>(Map<String, _CacheEntry<T>> cache, String key) {
    final entry = cache[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.createdAt) > _cacheTtl) {
      cache.remove(key);
      return null;
    }
    return entry.value;
  }

  static String? _extractError(dynamic details) {
    if (details is Map<String, dynamic> && details['error'] is String) {
      return details['error'] as String;
    }
    if (details is String && details.isNotEmpty) return details;
    return null;
  }
}

class _CacheEntry<T> {
  final T value;
  final DateTime createdAt;

  _CacheEntry(this.value) : createdAt = DateTime.now();
}

/// Typed exception for Neural Network API errors with user-friendly messages.
class NeuralNetworkException implements Exception {
  final String message;
  final String code;
  final String? failingStage;
  final int? httpStatus;
  final int? elapsedMs;

  const NeuralNetworkException(
    this.message, {
    this.code = 'error',
    this.failingStage,
    this.httpStatus,
    this.elapsedMs,
  });

  @override
  String toString() => message;
}
