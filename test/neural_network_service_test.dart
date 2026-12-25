import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget_buddy/core/models/ml_predictions.dart';
import 'package:budget_buddy/core/providers/ml_provider.dart';
import 'package:budget_buddy/services/neural_network_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('NeuralNetworkService Health & Error Handling', () {
    test('checkHealth parses healthy response from Render backend format', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/health');
        return http.Response(
          jsonEncode({
            'status': 'healthy',
            'authenticated_access': 'secured',
          }),
          200,
        );
      });

      final health = await NeuralNetworkService.checkHealth(httpClient: client);
      expect(health.isHealthy, isTrue);
      expect(health.status, 'healthy');
      expect(health.authenticatedAccess, 'secured');
    });

    test('checkHealth throws NeuralNetworkException on HTTP 500', () async {
      final client = MockClient(
        (_) async => http.Response('Internal Server Error', 500),
      );

      expect(
        () => NeuralNetworkService.checkHealth(httpClient: client),
        throwsA(isA<NeuralNetworkException>()),
      );
    });

    test('checkHealth retries once and surfaces timeout cleanly', () async {
      int attempts = 0;
      final client = MockClient((_) async {
        attempts++;
        throw TimeoutException('cold start');
      });

      await expectLater(
        () => NeuralNetworkService.checkHealth(httpClient: client),
        throwsA(
          isA<NeuralNetworkException>().having((e) => e.code, 'code', 'timeout'),
        ),
      );
      expect(attempts, 2);
    });

    test('checkHealth handles offline SocketException cleanly', () async {
      final client = MockClient((_) async {
        throw const SocketException('No route to host');
      });

      await expectLater(
        () => NeuralNetworkService.checkHealth(httpClient: client),
        throwsA(
          isA<NeuralNetworkException>().having((e) => e.code, 'code', 'offline'),
        ),
      );
    });
    test('withRetry stops immediately on upstream 401/403 (render_auth) without retrying', () async {
      int attempts = 0;
      await expectLater(
        () => NeuralNetworkService.withRetry(
          () async {
            attempts++;
            throw const FunctionException(
              status: 502,
              details: {
                'error': 'ML backend rejected server API key',
                'failing_stage': 'render_auth',
                'upstream_status': 401,
              },
            );
          },
          delay: Duration.zero,
        ),
        throwsA(isA<FunctionException>()),
      );
      expect(attempts, 1);

      int attempts403 = 0;
      await expectLater(
        () => NeuralNetworkService.withRetry(
          () async {
            attempts403++;
            throw const FunctionException(
              status: 502,
              details: {'upstream_status': 403},
            );
          },
          delay: Duration.zero,
        ),
        throwsA(isA<FunctionException>()),
      );
      expect(attempts403, 1);
    });

    test('withRetry retries once on transient non-auth 502/504 gateway errors', () async {
      int attempts = 0;
      final res = await NeuralNetworkService.withRetry(
        () async {
          attempts++;
          if (attempts == 1) {
            throw const FunctionException(
              status: 504,
              details: {'failing_stage': 'render_timeout'},
            );
          }
          return 'ok';
        },
        delay: Duration.zero,
      );
      expect(res, 'ok');
      expect(attempts, 2);
    });
  });

  group('ML Prediction Models JSON Deserialization', () {
    test('CategoryPrediction parses predicted_category and confidence', () {
      final pred = CategoryPrediction.fromJson({
        'predicted_category': 'Food',
        'confidence': 0.92,
      });
      expect(pred.predictedCategory, 'Food');
      expect(pred.confidence, 0.92);
    });

    test('ForecastPrediction parses predicted_expenditure and series', () {
      final pred = ForecastPrediction.fromJson({
        'predicted_expenditure': 18450.5,
        'trend': 'increasing',
        'predictions': [18450.5, 19100.0],
      });
      expect(pred.predictedAmount, 18450.5);
      expect(pred.trend, 'increasing');
      expect(pred.forecastSeries, [18450.5, 19100.0]);
    });

    test('AnomalyPrediction handles boolean and IsolationForest -1 outputs', () {
      final boolAnomaly = AnomalyPrediction.fromJson({
        'is_anomaly': true,
        'anomaly_score': 0.88,
        'reason': 'Amount exceeds typical category range',
      });
      expect(boolAnomaly.isAnomaly, isTrue);
      expect(boolAnomaly.anomalyScore, 0.88);

      final forestAnomaly = AnomalyPrediction.fromJson({
        'prediction': -1,
        'score': -0.42,
      });
      expect(forestAnomaly.isAnomaly, isTrue);

      final normal = AnomalyPrediction.fromJson({
        'is_anomaly': false,
        'prediction': 1,
      });
      expect(normal.isAnomaly, isFalse);
    });

    test('HybridAiResponse parses prediction, validation, warnings, meta, and null confidence', () {
      final res = HybridAiResponse.fromJson({
        'success': true,
        'prediction_log_id': 'log-123',
        'prediction': {'type': 'expense_forecast', 'value': 25000, 'raw': {'predicted_expenditure': 25000}},
        'validation': {'status': 'consistent', 'checks_passed': true, 'discrepancies': []},
        'ai_explanation': 'Your expected monthly expenditure is increasing.',
        'confidence': null,
        'warnings': [],
        'model_version': 'v1.0.0-render',
        'meta': {
          'prediction_source': 'render_model_inference',
          'explanation_source': 'llm_inference',
          'llm_model_used': 'meta-llama/llama-3.3-70b-instruct',
          'render_elapsed_ms': 420,
        },
      });
      expect(res.success, isTrue);
      expect(res.predictionType, 'expense_forecast');
      expect(res.predictionValue, 25000);
      expect(res.validation.status, 'consistent');
      expect(res.validation.checksPassed, isTrue);
      expect(res.confidence, isNull);
      expect(res.modelVersion, 'v1.0.0-render');
      expect(res.predictionSource, 'render_model_inference');
      expect(res.explanationSource, 'llm_inference');
      expect(res.llmModelUsed, 'meta-llama/llama-3.3-70b-instruct');
      expect(res.renderElapsedMs, 420);
    });

    test('ForecastSummary and AiInsightsState serialize cleanly for saved stale display', () {
      final ts = DateTime.utc(2026, 12, 25, 9, 0);
      final summary = ForecastSummary(
        history: const [
          MonthlyExpensePoint(monthKey: '2026-11', label: 'Nov', amount: 12000),
          MonthlyExpensePoint(monthKey: '2026-12', label: 'Dec', amount: 15000),
        ],
        prediction: ForecastPrediction(
          predictedAmount: 16500,
          trend: 'increasing',
        ),
        monthlyBudget: 20000,
        validationStatus: 'consistent',
        aiExplanation: 'Slightly above last month.',
        modelVersion: 'v1.0.0-render',
        explanationSource: 'llm_inference',
        llmModelUsed: 'meta-llama/llama-3.3-70b-instruct',
        updatedAt: ts,
      );

      final restored = ForecastSummary.fromJson(
        summary.toJson(),
        isStale: true,
        staleErrorMessage: 'Service temporarily unavailable',
      );
      expect(restored.isStale, isTrue);
      expect(restored.staleErrorMessage, 'Service temporarily unavailable');
      expect(restored.prediction.predictedAmount, 16500);
      expect(restored.history.length, 2);
      expect(restored.explanationSource, 'llm_inference');
      expect(restored.updatedAt, ts);

      final insightsState = AiInsightsState(
        insights: const [
          AiFinancialInsight(
            title: 'Within Expected Budget Range',
            message: 'Predicted expenses are ~83% of your monthly budget.',
            badge: 'Spending Forecast',
            severity: InsightSeverity.positive,
          ),
        ],
        updatedAt: ts,
      );
      final restoredInsights = AiInsightsState.fromJson(
        insightsState.toJson(),
        isStale: true,
        errorMessage: 'Timeout',
      );
      expect(restoredInsights.isStale, isTrue);
      expect(restoredInsights.insights.length, 1);
      expect(restoredInsights.insights.first.title, 'Within Expected Budget Range');
      expect(restoredInsights.updatedAt, ts);
    });
  });

  group('Input Validation & Monthly History Builder', () {
    test('predictCategory rejects invalid amount or empty location', () async {
      await expectLater(
        () => NeuralNetworkService.predictCategory(
          amount: 0,
          transactionType: 'expense',
          location: 'Swiggy',
        ),
        throwsA(isA<NeuralNetworkException>()
            .having((e) => e.code, 'code', 'validation')),
      );

      await expectLater(
        () => NeuralNetworkService.predictCategory(
          amount: 250,
          transactionType: 'expense',
          location: '   ',
        ),
        throwsA(isA<NeuralNetworkException>()
            .having((e) => e.code, 'code', 'validation')),
      );
    });

    test('predictForecast rejects empty lagHistory', () async {
      await expectLater(
        () => NeuralNetworkService.predictForecast(lagHistory: []),
        throwsA(isA<NeuralNetworkException>()
            .having((e) => e.code, 'code', 'validation')),
      );
    });

    test('buildMonthlyExpenseHistory groups expenses chronologically', () {
      final txs = [
        {
          'type': 'expense',
          'amount': 5000,
          'transaction_date': '2026-10-05',
        },
        {
          'type': 'expense',
          'amount': 3000,
          'transaction_date': '2026-10-20',
        },
        {
          'type': 'income',
          'amount': 50000,
          'transaction_date': '2026-10-01',
        },
        {
          'type': 'expense',
          'amount': 9500,
          'transaction_date': '2026-11-12',
        },
      ];

      final history = buildMonthlyExpenseHistory(txs);
      expect(history.length, 2);
      expect(history[0].monthKey, '2026-10');
      expect(history[0].amount, 8000);
      expect(history[1].monthKey, '2026-11');
      expect(history[1].amount, 9500);
    });
  });
}
