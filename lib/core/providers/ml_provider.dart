import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/neural_network_service.dart';
import '../models/ml_predictions.dart';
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
}

class ForecastSummary {
  final List<MonthlyExpensePoint> history;
  final ForecastPrediction prediction;
  final double? monthlyBudget;
  final String validationStatus;
  final String? aiExplanation;
  final List<String> warnings;
  final String modelVersion;

  const ForecastSummary({
    required this.history,
    required this.prediction,
    this.monthlyBudget,
    this.validationStatus = 'unverified',
    this.aiExplanation,
    this.warnings = const [],
    this.modelVersion = 'current',
  });

  double? get predictedBudgetUsagePct {
    if (monthlyBudget == null || monthlyBudget! <= 0) return null;
    return (prediction.predictedAmount / monthlyBudget!) * 100;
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
/// a monthly spending forecast from `POST /predict/forecast`.
final expenseForecastProvider =
    FutureProvider.autoDispose<ForecastSummary?>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return null;

  final transactions = await ref.watch(transactionsProvider.future);
  final budgets = await ref.watch(budgetsProvider.future);

  final history = buildMonthlyExpenseHistory(transactions, maxMonths: 6);
  if (history.isEmpty) return null;

  final lagHistory = history.map((e) => e.amount).toList();
  late final ForecastPrediction prediction;
  String validationStatus = 'unverified';
  String? aiExplanation;
  List<String> warnings = const [];
  String modelVersion = 'current';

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
  } catch (_) {
    prediction = await NeuralNetworkService.predictForecast(
      lagHistory: lagHistory,
    );
  }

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

  return ForecastSummary(
    history: history,
    prediction: prediction,
    monthlyBudget: overallBudget,
    validationStatus: validationStatus,
    aiExplanation: aiExplanation,
    warnings: warnings,
    modelVersion: modelVersion,
  );
});

/// Analyzes up to 5 recent expense transactions via `POST /predict/anomaly`.
final recentAnomaliesProvider =
    FutureProvider.autoDispose<List<TransactionAnomalyItem>>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return const [];

  final transactions = await ref.watch(transactionsProvider.future);
  final recentExpenses = transactions
      .where((t) => t['type'] == 'expense' && ((t['amount'] as num?) ?? 0) > 0)
      .take(5)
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
    } catch (_) {
      // Skip individual failures gracefully so one failed check doesn't break the UI
    }
  }

  return results;
});

/// Combines actual financial data with ML forecast & anomaly predictions
/// to produce grounded financial insights without fabricating numbers.
final aiFinancialInsightsProvider =
    FutureProvider.autoDispose<List<AiFinancialInsight>>((ref) async {
  final isGuest = ref.watch(isGuestProvider);
  if (isGuest) return const [];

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

  return insights;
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
