// Typed models for Budget Buddy Neural Network (FastAPI) responses.

class MlHealthStatus {
  final String status;
  final String authenticatedAccess;

  const MlHealthStatus({
    required this.status,
    required this.authenticatedAccess,
  });

  bool get isHealthy => status.toLowerCase() == 'healthy';

  factory MlHealthStatus.fromJson(Map<String, dynamic> json) {
    return MlHealthStatus(
      status: (json['status'] as String?) ?? 'unknown',
      authenticatedAccess:
          (json['authenticated_access'] as String?) ?? 'unknown',
    );
  }
}

class CategoryPrediction {
  final String predictedCategory;
  final double? confidence;
  final Map<String, dynamic> raw;

  const CategoryPrediction({
    required this.predictedCategory,
    this.confidence,
    this.raw = const {},
  });

  factory CategoryPrediction.fromJson(Map<String, dynamic> json) {
    final category = _firstNonEmptyString(json, [
          'predicted_category',
          'category',
          'prediction',
          'label',
        ]) ??
        'Other';

    final conf = _firstDouble(json, [
      'confidence',
      'probability',
      'score',
      'confidence_score',
    ]);

    return CategoryPrediction(
      predictedCategory: category,
      confidence: conf,
      raw: json,
    );
  }
}

class ForecastPrediction {
  final double predictedAmount;
  final String? trend;
  final double? confidence;
  final List<double> forecastSeries;
  final Map<String, dynamic> raw;

  const ForecastPrediction({
    required this.predictedAmount,
    this.trend,
    this.confidence,
    this.forecastSeries = const [],
    this.raw = const {},
  });

  factory ForecastPrediction.fromJson(Map<String, dynamic> json) {
    final direct = _firstDouble(json, [
      'predicted_expenditure',
      'predicted_expense',
      'predicted_amount',
      'forecast',
      'prediction',
      'next_month',
      'amount',
    ]);

    final rawList = json['predictions'] ?? json['forecast_series'];
    final series = <double>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is num) series.add(item.toDouble());
      }
    }

    final predicted = direct ?? (series.isNotEmpty ? series.first : 0.0);
    final trend = _firstNonEmptyString(json, ['trend', 'direction']);
    final conf = _firstDouble(json, ['confidence', 'r2_score', 'score']);

    return ForecastPrediction(
      predictedAmount: predicted < 0 ? 0.0 : predicted,
      trend: trend,
      confidence: conf,
      forecastSeries: series,
      raw: json,
    );
  }

  Map<String, dynamic> toJson() => {
        'predicted_expenditure': predictedAmount,
        if (trend != null) 'trend': trend,
        if (confidence != null) 'confidence': confidence,
        'predictions': forecastSeries,
      };
}

class AnomalyPrediction {
  final bool isAnomaly;
  final double? anomalyScore;
  final String? reason;
  final Map<String, dynamic> raw;

  const AnomalyPrediction({
    required this.isAnomaly,
    this.anomalyScore,
    this.reason,
    this.raw = const {},
  });

  factory AnomalyPrediction.fromJson(Map<String, dynamic> json) {
    bool anomaly = false;
    final boolVal = json['is_anomaly'] ?? json['anomaly'] ?? json['is_unusual'];
    if (boolVal is bool) {
      anomaly = boolVal;
    } else if (boolVal is num) {
      anomaly = boolVal == -1 || boolVal == 1 && json['is_anomaly'] != null;
    } else if (json['prediction'] is num) {
      // IsolationForest style: -1 indicates anomaly, 1 indicates normal
      anomaly = (json['prediction'] as num) == -1;
    } else if (json['prediction'] is String) {
      final p = (json['prediction'] as String).toLowerCase();
      anomaly = p.contains('anomaly') || p.contains('unusual');
    }

    final score = _firstDouble(json, [
      'anomaly_score',
      'score',
      'confidence',
      'probability',
    ]);

    final reason = _firstNonEmptyString(json, [
      'reason',
      'message',
      'explanation',
      'status',
    ]);

    return AnomalyPrediction(
      isAnomaly: anomaly,
      anomalyScore: score,
      reason: reason,
      raw: json,
    );
  }
}

enum InsightSeverity { positive, info, warning }

class AiFinancialInsight {
  final String title;
  final String message;
  final String badge;
  final InsightSeverity severity;

  const AiFinancialInsight({
    required this.title,
    required this.message,
    required this.badge,
    required this.severity,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'message': message,
        'badge': badge,
        'severity': severity.name,
      };

  factory AiFinancialInsight.fromJson(Map<String, dynamic> json) {
    final sevName = (json['severity'] as String?) ?? 'info';
    final sev = InsightSeverity.values.firstWhere(
      (s) => s.name == sevName,
      orElse: () => InsightSeverity.info,
    );
    return AiFinancialInsight(
      title: (json['title'] as String?) ?? 'AI Insight',
      message: (json['message'] as String?) ?? '',
      badge: (json['badge'] as String?) ?? 'ML Analyzed',
      severity: sev,
    );
  }
}

class HybridValidation {
  final String status; // 'consistent' | 'inconsistent' | 'unverified'
  final bool checksPassed;
  final List<String> discrepancies;

  const HybridValidation({
    required this.status,
    required this.checksPassed,
    this.discrepancies = const [],
  });

  factory HybridValidation.fromJson(Map<String, dynamic> json) {
    final rawDisc = json['discrepancies'];
    final discrepancies = rawDisc is List
        ? rawDisc.whereType<String>().toList()
        : const <String>[];
    return HybridValidation(
      status: (json['status'] as String?) ?? 'unverified',
      checksPassed: json['checks_passed'] == true,
      discrepancies: discrepancies,
    );
  }
}

class HybridAiResponse {
  final bool success;
  final String? predictionLogId;
  final String predictionType;
  final dynamic predictionValue;
  final Map<String, dynamic> rawPrediction;
  final HybridValidation validation;
  final String aiExplanation;
  final double? confidence;
  final List<String> warnings;
  final String modelVersion;
  final String predictionSource;
  final String explanationSource;
  final String? llmModelUsed;
  final int? renderElapsedMs;

  const HybridAiResponse({
    required this.success,
    this.predictionLogId,
    required this.predictionType,
    required this.predictionValue,
    this.rawPrediction = const {},
    required this.validation,
    required this.aiExplanation,
    this.confidence,
    this.warnings = const [],
    this.modelVersion = 'current',
    this.predictionSource = 'unknown',
    this.explanationSource = 'unknown',
    this.llmModelUsed,
    this.renderElapsedMs,
  });

  factory HybridAiResponse.fromJson(Map<String, dynamic> json) {
    final pred = (json['prediction'] as Map<String, dynamic>?) ?? const {};
    final val = (json['validation'] as Map<String, dynamic>?) ?? const {};
    final meta = (json['meta'] as Map<String, dynamic>?) ?? const {};
    final rawWarn = json['warnings'];
    final warnings =
        rawWarn is List ? rawWarn.whereType<String>().toList() : const <String>[];
    final confRaw = json['confidence'];
    final conf = confRaw is num ? confRaw.toDouble() : null;

    return HybridAiResponse(
      success: json['success'] == true,
      predictionLogId: json['prediction_log_id'] as String?,
      predictionType: (pred['type'] as String?) ?? 'unknown',
      predictionValue: pred['value'],
      rawPrediction: (pred['raw'] as Map<String, dynamic>?) ?? const {},
      validation: HybridValidation.fromJson(val),
      aiExplanation: (json['ai_explanation'] as String?) ?? '',
      confidence: conf,
      warnings: warnings,
      modelVersion: (json['model_version'] as String?) ?? 'current',
      predictionSource: (meta['prediction_source'] as String?) ?? 'unknown',
      explanationSource: (meta['explanation_source'] as String?) ?? 'unknown',
      llmModelUsed: meta['llm_model_used'] as String?,
      renderElapsedMs: (meta['render_elapsed_ms'] as num?)?.toInt(),
    );
  }
}

class MlMonitoringMetrics {
  final int totalPredictions;
  final int consistentPredictions;
  final int inconsistentPredictions;
  final int totalFeedbackEvents;
  final double? categoryCorrectionRatePct;
  final List<Map<String, dynamic>> modelVersions;
  final List<Map<String, dynamic>> trainingEvents;

  const MlMonitoringMetrics({
    required this.totalPredictions,
    required this.consistentPredictions,
    required this.inconsistentPredictions,
    required this.totalFeedbackEvents,
    this.categoryCorrectionRatePct,
    this.modelVersions = const [],
    this.trainingEvents = const [],
  });

  factory MlMonitoringMetrics.fromJson(Map<String, dynamic> json) {
    return MlMonitoringMetrics(
      totalPredictions: (json['total_predictions'] as num?)?.toInt() ?? 0,
      consistentPredictions:
          (json['consistent_predictions'] as num?)?.toInt() ?? 0,
      inconsistentPredictions:
          (json['inconsistent_predictions'] as num?)?.toInt() ?? 0,
      totalFeedbackEvents:
          (json['total_feedback_events'] as num?)?.toInt() ?? 0,
      categoryCorrectionRatePct:
          (json['category_correction_rate_pct'] as num?)?.toDouble(),
      modelVersions: (json['model_versions'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const [],
      trainingEvents: (json['training_events'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const [],
    );
  }
}

String? _firstNonEmptyString(Map<String, dynamic> json, List<String> keys) {
  for (final k in keys) {
    final val = json[k];
    if (val is String && val.trim().isNotEmpty) {
      return val.trim();
    }
  }
  return null;
}

double? _firstDouble(Map<String, dynamic> json, List<String> keys) {
  for (final k in keys) {
    final val = json[k];
    if (val is num) return val.toDouble();
    if (val is String) {
      final parsed = double.tryParse(val);
      if (parsed != null) return parsed;
    }
  }
  return null;
}
