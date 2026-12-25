import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/neural_network_service.dart';
import '../models/ml_predictions.dart';
import '../services/ml_cache_service.dart';
import '../supabase_client.dart';
import 'auth_provider.dart';
import 'data_providers.dart';

class MonthlyExpensePoint {
  final String monthKey; // YYYY-MM
  final String label; // e.g., Oct
  final double amount;

  const MonthlyExpensePoint({
    required this.monthKey,
    required this.label,
    required this.amount,
  });

  Map<String, dynamic> toJson() => {
        'monthKey': monthKey,
        'label': label,
        'amount': amount,
      };

  factory MonthlyExpensePoint.fromJson(Map<String, dynamic> json) {
    return MonthlyExpensePoint(
      monthKey: (json['monthKey'] as String?) ?? '',
      label: (json['label'] as String?) ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class ForecastSummary {
  final List<MonthlyExpensePoint> history;
  final ForecastPrediction prediction;
  final double? monthlyBudget;
  final String validationStatus;
  final String? aiExplanation;
  final List<String> warnings;
  final String modelVersion;
  final String explanationSource;
  final String? llmModelUsed;
  final int? renderElapsedMs;
  final DateTime? updatedAt;
  final bool isStale;
  final String? staleErrorMessage;

  const ForecastSummary({
    required this.history,
    required this.prediction,
    this.monthlyBudget,
    this.validationStatus = 'unverified',
    this.aiExplanation,
    this.warnings = const [],
    this.modelVersion = 'current',
    this.explanationSource = 'unknown',
    this.llmModelUsed,
    this.renderElapsedMs,
    this.updatedAt,
    this.isStale = false,
    this.staleErrorMessage,
  });

  double? get predictedBudgetUsagePct {
    if (monthlyBudget == null || monthlyBudget! <= 0) return null;
    return (prediction.predictedAmount / monthlyBudget!) * 100;
  }

  Map<String, dynamic> toJson() => {
        'history': history.map((e) => e.toJson()).toList(),
        'prediction': prediction.toJson(),
        'monthlyBudget': monthlyBudget,
        'validationStatus': validationStatus,
        'aiExplanation': aiExplanation,
        'warnings': warnings,
        'modelVersion': modelVersion,
        'explanationSource': explanationSource,
        'llmModelUsed': llmModelUsed,
        'renderElapsedMs': renderElapsedMs,
        'updatedAt': (updatedAt ?? DateTime.now()).toIso8601String(),
      };

  factory ForecastSummary.fromJson(
    Map<String, dynamic> json, {
    bool isStale = false,
    String? staleErrorMessage,
  }) {
    final histList = (json['history'] as List?)
            ?.whereType<Map>()
            .map((m) =>
                MonthlyExpensePoint.fromJson(Map<String, dynamic>.from(m)))
            .toList() ??
        const <MonthlyExpensePoint>[];
    final predMap = json['prediction'] is Map
        ? Map<String, dynamic>.from(json['prediction'] as Map)
        : <String, dynamic>{};
    return ForecastSummary(
      history: histList,
      prediction: ForecastPrediction.fromJson(predMap),
      monthlyBudget: (json['monthlyBudget'] as num?)?.toDouble(),
      validationStatus: (json['validationStatus'] as String?) ?? 'unverified',
      aiExplanation: json['aiExplanation'] as String?,
      warnings: (json['warnings'] as List?)?.whereType<String>().toList() ??
          const [],
      modelVersion: (json['modelVersion'] as String?) ?? 'current',
      explanationSource: (json['explanationSource'] as String?) ?? 'unknown',
      llmModelUsed: json['llmModelUsed'] as String?,
      renderElapsedMs: (json['renderElapsedMs'] as num?)?.toInt(),
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String)
          : null,
      isStale: isStale,
      staleErrorMessage: staleErrorMessage,
    );
  }
}

class AiInsightsState {
  final List<AiFinancialInsight> insights;
  final DateTime? updatedAt;
  final bool isStale;
  final String? errorMessage;

  const AiInsightsState({
    required this.insights,
    this.updatedAt,
    this.isStale = false,
    this.errorMessage,
  });

  Map<String, dynamic> toJson() => {
        'insights': insights.map((e) => e.toJson()).toList(),
        'updatedAt': (updatedAt ?? DateTime.now()).toIso8601String(),
      };

  factory AiInsightsState.fromJson(
    Map<String, dynamic> json, {
    bool isStale = false,
    String? errorMessage,
  }) {
    final list = (json['insights'] as List?)
            ?.whereType<Map>()
            .map((m) => AiFinancialInsight.fromJson(Map<String, dynamic>.from(m)))
            .toList() ??
        const <AiFinancialInsight>[];
    return AiInsightsState(
      insights: list,
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String)
          : null,
      isStale: isStale,
      errorMessage: errorMessage,
    );
  }
}

class TransactionAnomalyItem {
  final Map<String, dynamic> transaction;
  final AnomalyPrediction prediction;
  final String validationStatus;
  final String? predictionLogId;
  final List<String> warnings;

  const TransactionAnomalyItem({
    required this.transaction,
    required this.prediction,
    this.validationStatus = 'unverified',
    this.predictionLogId,
    this.warnings = const [],
  });
}

/// Checks Render FastAPI backend health (`GET /health`).
final mlHealthProvider = FutureProvider.autoDispose<MlHealthStatus>((ref) async {
  return NeuralNetworkService.checkHealth();
});

/// Computes monthly expense history from real transactions and requests
/// a monthly spending forecast from `ai-orchestrator` (with fallback to `ml-proxy`
/// only when orchestration itself fails, never hiding `render_auth` / `config` errors).
/// Persists the last successful forecast in Hive so outages or restarts still show
/// the saved prediction with its last-updated time and a retry button.
final expenseForecastProvider =
    FutureProvider.autoDispose<ForecastSummary?>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return null;

  final userId = SupabaseClientHelper.currentUser?.id;
  if (userId == null) return null;

  final transactions = await ref.watch(transactionsProvider.future);
  final budgets = await ref.watch(budgetsProvider.future);

  final history = buildMonthlyExpenseHistory(transactions, maxMonths: 6);
  if (history.isEmpty) return null;

  final lagHistory = history.map((e) => e.amount).toList();
  double? overallBudget;
  if (budgets.isNotEmpty) {
    final overall = budgets.firstWhere(
      (b) => b['category_id'] == null,
      orElse: () => <String, dynamic>{},
    );
    if (overall.isNotEmpty) {
      overallBudget = (overall['amount'] as num?)?.toDouble();
    } else {
      overallBudget = budgets.fold<double>(
        0.0,
        (sum, b) => sum + ((b['amount'] as num?)?.toDouble() ?? 0.0),
      );
    }
  }

  try {
    late final ForecastPrediction prediction;
    String validationStatus = 'unverified';
    String? aiExplanation;
    List<String> warnings = const [];
    String modelVersion = 'current';
    String explanationSource = 'unknown';
    String? llmModelUsed;
    int? renderElapsedMs;

    try {
      final hybrid = await NeuralNetworkService.predictHybrid(
        endpoint: '/predict/forecast',
        payload: {'lag_history': lagHistory},
      );
      prediction = ForecastPrediction.fromJson(hybrid.rawPrediction);
      validationStatus = hybrid.validation.status;
      aiExplanation =
          hybrid.aiExplanation.isNotEmpty ? hybrid.aiExplanation : null;
      warnings = hybrid.warnings;
      modelVersion = hybrid.modelVersion;
      explanationSource = hybrid.explanationSource;
      llmModelUsed = hybrid.llmModelUsed;
      renderElapsedMs = hybrid.renderElapsedMs;
    } on NeuralNetworkException catch (e) {
      // Never issue a fallback request to ml-proxy when ai-orchestrator already
      // failed at Render, auth, config, network, or timeout.
      if (e.code != 'http_404') {
        rethrow;
      }
      prediction = await NeuralNetworkService.predictForecast(
        lagHistory: lagHistory,
      );
      explanationSource = 'ml_proxy_fallback';
      warnings = ['Hybrid explanation unavailable; showing raw ML forecast.'];
    }

    final summary = ForecastSummary(
      history: history,
      prediction: prediction,
      monthlyBudget: overallBudget,
      validationStatus: validationStatus,
      aiExplanation: aiExplanation,
      warnings: warnings,
      modelVersion: modelVersion,
      explanationSource: explanationSource,
      llmModelUsed: llmModelUsed,
      renderElapsedMs: renderElapsedMs,
      updatedAt: DateTime.now(),
      isStale: false,
    );

    await MlCacheService.saveForecast(userId, summary.toJson());
    return summary;
  } catch (e) {
    final cached = await MlCacheService.loadForecast(userId);
    if (cached != null) {
      return ForecastSummary.fromJson(
        cached,
        isStale: true,
        staleErrorMessage: e.toString(),
      );
    }
    rethrow;
  }
});

/// Analyzes up to 3 recent expense transactions via `POST /predict/anomaly`.
final recentAnomaliesProvider =
    FutureProvider.autoDispose<List<TransactionAnomalyItem>>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return const [];

  // Wait for forecast check first when history exists so we don't fire
  // redundant Render calls if auth/network/backend is failing.
  final forecastAsync = ref.watch(expenseForecastProvider);
  if (forecastAsync.hasError) {
    return const [];
  }

  final transactions = await ref.watch(transactionsProvider.future);
  final recentExpenses = transactions
      .where((t) => t['type'] == 'expense' && ((t['amount'] as num?) ?? 0) > 0)
      .take(3)
      .toList();

  if (recentExpenses.isEmpty) return const [];

  final results = <TransactionAnomalyItem>[];
  for (final tx in recentExpenses) {
    final amount = (tx['amount'] as num).toDouble();
    final catName =
        (tx['categories']?['name'] ?? tx['category_name'] ?? 'Other')
            .toString();
    final note = (tx['note'] as String?)?.trim();
    final location = (note != null && note.isNotEmpty) ? note : catName;

    try {
      final hybrid = await NeuralNetworkService.predictHybrid(
        endpoint: '/predict/anomaly',
        payload: {
          'amount': amount,
          'transaction_type': 'expense',
          'location': location,
        },
        skipLlm: true,
      );
      final prediction = AnomalyPrediction.fromJson(hybrid.rawPrediction);
      if (prediction.isAnomaly) {
        results.add(TransactionAnomalyItem(
          transaction: tx,
          prediction: prediction,
          validationStatus: hybrid.validation.status,
          predictionLogId: hybrid.predictionLogId,
          warnings: hybrid.warnings,
        ));
      }
    } on NeuralNetworkException {
      // Stop immediately on any auth, config, network, timeout, or upstream error.
      break;
    } catch (_) {
      // Skip individual unexpected errors gracefully.
    }
  }

  return results;
});

/// Combines actual financial data with ML forecast & anomaly predictions.
/// Persists the latest insights in Hive so restarts/outages preserve them.
final aiFinancialInsightsStateProvider =
    FutureProvider.autoDispose<AiInsightsState>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return const AiInsightsState(insights: []);

  final userId = SupabaseClientHelper.currentUser?.id;
  if (userId == null) return const AiInsightsState(insights: []);

  try {
    final totals = await ref.watch(monthlyTotalsProvider.future);
    final forecast = await ref.watch(expenseForecastProvider.future);
    final anomalies = await ref.watch(recentAnomaliesProvider.future);

    final insights = <AiFinancialInsight>[];
    final currentSpent = totals['expense'] ?? 0.0;

    if (forecast != null) {
      final predicted = forecast.prediction.predictedAmount;
      final history = forecast.history;

      if (history.length >= 2) {
        final prev = history[history.length - 2].amount;
        final curr = history.last.amount;
        if (prev > 0 && curr > prev * 1.1) {
          final pct = (((curr - prev) / prev) * 100).round();
          insights.add(AiFinancialInsight(
            title: 'Spending Trend Up $pct%',
            message:
                'Your recent monthly spending increased compared with the previous month.',
            badge: 'ML Analyzed',
            severity: InsightSeverity.warning,
          ));
        } else if (prev > 0 && curr <= prev) {
          insights.add(const AiFinancialInsight(
            title: 'Controlled Spending Trend',
            message:
                'Your monthly spending is steady or lower compared with the previous month.',
            badge: 'ML Analyzed',
            severity: InsightSeverity.positive,
          ));
        }
      }

      final budget = forecast.monthlyBudget;
      if (budget != null && budget > 0) {
        if (predicted > budget) {
          insights.add(AiFinancialInsight(
            title: 'Forecast May Exceed Budget',
            message:
                'AI predicts ₹${predicted.toStringAsFixed(0)} next month, above your ₹${budget.toStringAsFixed(0)} budget.',
            badge: 'Spending Forecast',
            severity: InsightSeverity.warning,
          ));
        } else {
          final pct = (predicted / budget * 100).round();
          insights.add(AiFinancialInsight(
            title: 'Within Expected Budget Range',
            message:
                'Predicted expenses (₹${predicted.toStringAsFixed(0)}) are ~$pct% of your monthly budget.',
            badge: 'Spending Forecast',
            severity: InsightSeverity.positive,
          ));
        }
      } else if (predicted > 0 && currentSpent > 0) {
        insights.add(AiFinancialInsight(
          title: 'Next Month AI Forecast',
          message:
              'Based on your history, expected spending next month is ₹${predicted.toStringAsFixed(0)}.',
          badge: 'Spending Forecast',
          severity: InsightSeverity.info,
        ));
      }
    }

    if (anomalies.isNotEmpty) {
      final top = anomalies.first;
      final tx = top.transaction;
      final amt = ((tx['amount'] as num?) ?? 0).toStringAsFixed(0);
      final cat =
          (tx['categories']?['name'] ?? tx['category_name'] ?? 'Expense')
              .toString();
      insights.add(AiFinancialInsight(
        title: 'Unusual Spending Detected',
        message:
            '₹$amt in $cat stands out from your usual pattern. Review it in Recent Activity.',
        badge: 'Anomaly Check',
        severity: InsightSeverity.warning,
      ));
    }

    final state = AiInsightsState(
      insights: insights,
      updatedAt: forecast?.updatedAt ?? DateTime.now(),
      isStale: forecast?.isStale ?? false,
      errorMessage: forecast?.staleErrorMessage,
    );

    if (!state.isStale && insights.isNotEmpty) {
      await MlCacheService.saveInsights(userId, state.toJson());
    }
    return state;
  } catch (e) {
    final cached = await MlCacheService.loadInsights(userId);
    if (cached != null) {
      return AiInsightsState.fromJson(
        cached,
        isStale: true,
        errorMessage: e.toString(),
      );
    }
    rethrow;
  }
});

/// Backwards-compatible provider exposing just the insight list.
final aiFinancialInsightsProvider =
    FutureProvider.autoDispose<List<AiFinancialInsight>>((ref) async {
  final state = await ref.watch(aiFinancialInsightsStateProvider.future);
  return state.insights;
});

/// Groups expense transactions into chronological monthly totals (up to [maxMonths]).
List<MonthlyExpensePoint> buildMonthlyExpenseHistory(
  List<Map<String, dynamic>> transactions, {
  int maxMonths = 6,
}) {
  const monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  final totalsByMonth = <String, double>{};
  for (final tx in transactions) {
    if (tx['type'] != 'expense') continue;
    final dateStr = tx['transaction_date'] as String?;
    if (dateStr == null || dateStr.length < 7) continue;
    final monthKey = dateStr.substring(0, 7); // YYYY-MM
    final amount = (tx['amount'] as num?)?.toDouble() ?? 0.0;
    if (amount <= 0) continue;
    totalsByMonth[monthKey] = (totalsByMonth[monthKey] ?? 0.0) + amount;
  }

  final sortedKeys = totalsByMonth.keys.toList()..sort();
  final recentKeys = sortedKeys.length > maxMonths
      ? sortedKeys.sublist(sortedKeys.length - maxMonths)
      : sortedKeys;

  return recentKeys.map((key) {
    final parts = key.split('-');
    final monthNum = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 1;
    final label = monthNames[(monthNum - 1).clamp(0, 11)];
    return MonthlyExpensePoint(
      monthKey: key,
      label: label,
      amount: totalsByMonth[key] ?? 0.0,
    );
  }).toList();
}
