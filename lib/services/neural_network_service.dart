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
  }) async {
    final user = SupabaseClientHelper.currentUser;
    if (user == null) {
      throw const NeuralNetworkException(
        'Sign in to use cloud AI predictions.',
        code: 'auth_required',
      );
    }

    try {
      final response = await _withRetry(
        () => SupabaseClientHelper.client.functions
            .invoke(functionName, body: body)
            .timeout(AppConstants.mlRequestTimeout),
      );

      final data = response.data;
      if (data is Map<String, dynamic>) {
        if (data['error'] is String) {
          throw NeuralNetworkException(
            data['error'] as String,
            code: 'server_error',
          );
        }
        return data;
      }

      throw const NeuralNetworkException(
        'Unexpected response format from AI proxy.',
        code: 'invalid_json',
      );
    } on NeuralNetworkException {
      rethrow;
    } on FunctionException catch (e) {
      final status = e.status;
      final detail = _extractError(e.details);
      if (status == 401) {
        throw const NeuralNetworkException(
          'Session expired. Please sign in again for AI predictions.',
          code: 'unauthorized',
        );
      } else if (status == 503) {
        throw NeuralNetworkException(
          detail ?? 'ML backend secret is not configured on the server.',
          code: 'not_configured',
        );
      } else if (status == 504) {
        throw const NeuralNetworkException(
          'AI engine is waking up (cold start). Please try again shortly.',
          code: 'timeout',
        );
      } else if (status == 422 || status == 400) {
        throw NeuralNetworkException(
          detail ?? 'Invalid transaction input for AI model.',
          code: 'validation',
        );
      }
      throw NeuralNetworkException(
        detail ?? 'AI prediction service unavailable (HTTP $status).',
        code: 'http_$status',
      );
    } on TimeoutException {
      throw const NeuralNetworkException(
        'AI engine is waking up (timeout). Please try again.',
        code: 'timeout',
      );
    } on SocketException {
      throw const NeuralNetworkException(
        'Offline: unable to reach AI prediction service.',
        code: 'offline',
      );
    } catch (e) {
      if (e is NeuralNetworkException) rethrow;
      debugPrint('[NeuralNetworkService] _invokeProxy error: $e');
      throw const NeuralNetworkException(
        'AI prediction failed. You can continue manually.',
        code: 'unknown',
      );
    }
  }

  static Future<T> _withRetry<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on TimeoutException {
      // Single retry for Render free-tier cold-start delays
      await Future<void>.delayed(const Duration(seconds: 2));
      return await fn();
    } on SocketException {
      await Future<void>.delayed(const Duration(seconds: 1));
      return await fn();
    } on FunctionException catch (e) {
      if (e.status == 502 || e.status == 504) {
        await Future<void>.delayed(const Duration(seconds: 2));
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

  const NeuralNetworkException(this.message, {this.code = 'error'});

  @override
  String toString() => message;
}
