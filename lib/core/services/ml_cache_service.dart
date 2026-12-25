import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// Persists the last successful AI forecast & insights per user in Hive
/// so timeouts, offline periods, or app restarts still show the saved
/// prediction with its last-updated timestamp and a retry option.
class MlCacheService {
  MlCacheService._();

  static const String boxName = 'ml_predictions_cache';

  static String _forecastKey(String userId) => 'forecast_$userId';
  static String _insightsKey(String userId) => 'insights_$userId';

  static Future<Box?> _openBox() async {
    try {
      if (Hive.isBoxOpen(boxName)) {
        return Hive.box(boxName);
      }
      return await Hive.openBox(boxName);
    } catch (e) {
      debugPrint('[MlCacheService] Unable to open cache box: $e');
      return null;
    }
  }

  static Future<void> saveForecast(
    String userId,
    Map<String, dynamic> payload,
  ) async {
    final box = await _openBox();
    if (box == null) return;
    try {
      await box.put(_forecastKey(userId), jsonEncode(payload));
    } catch (e) {
      debugPrint('[MlCacheService] saveForecast error: $e');
    }
  }

  static Future<Map<String, dynamic>?> loadForecast(String userId) async {
    final box = await _openBox();
    if (box == null) return null;
    try {
      final raw = box.get(_forecastKey(userId));
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      }
    } catch (e) {
      debugPrint('[MlCacheService] loadForecast error: $e');
    }
    return null;
  }

  static Future<void> saveInsights(
    String userId,
    Map<String, dynamic> payload,
  ) async {
    final box = await _openBox();
    if (box == null) return;
    try {
      await box.put(_insightsKey(userId), jsonEncode(payload));
    } catch (e) {
      debugPrint('[MlCacheService] saveInsights error: $e');
    }
  }

  static Future<Map<String, dynamic>?> loadInsights(String userId) async {
    final box = await _openBox();
    if (box == null) return null;
    try {
      final raw = box.get(_insightsKey(userId));
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      }
    } catch (e) {
      debugPrint('[MlCacheService] loadInsights error: $e');
    }
    return null;
  }

  static Future<void> clearForUser(String userId) async {
    final box = await _openBox();
    if (box == null) return;
    try {
      await box.delete(_forecastKey(userId));
      await box.delete(_insightsKey(userId));
    } catch (_) {}
  }

  static Future<void> clearAll() async {
    final box = await _openBox();
    if (box == null) return;
    try {
      await box.clear();
    } catch (_) {}
  }
}
