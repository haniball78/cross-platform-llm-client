import 'package:get/get.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../core/constants.dart';

class HiveService extends GetxService {
  late Box _sessionsBox;
  late Box _messagesBox;
  late Box _tasksBox;
  late Box _settingsBox;

  Box get sessionsBox => _sessionsBox;
  Box get messagesBox => _messagesBox;
  Box get tasksBox => _tasksBox;
  Box get settingsBox => _settingsBox;

  Future<HiveService> init() async {
    _sessionsBox = await Hive.openBox(AppConstants.chatSessionsBox);
    _messagesBox = await Hive.openBox(AppConstants.chatMessagesBox);
    _tasksBox = await Hive.openBox(AppConstants.tasksBox);
    _settingsBox = await Hive.openBox(AppConstants.settingsBox);
    // Preserve current local-server settings and purge obsolete provider data.
    // Any new server_* setting must be added here or it is wiped on launch.
    const currentServerKeys = {
      AppConstants.keyServerApiKey,
      AppConstants.keyServerUseApiKey,
      AppConstants.keyServerAllowNetwork,
    };
    final obsoleteServerKeys = _settingsBox.keys.where((key) =>
        key is String &&
        key.startsWith('server_') &&
        !currentServerKeys.contains(key));
    await _settingsBox.deleteAll(obsoleteServerKeys);
    return this;
  }

  // ─── Settings helpers ───────────────────────────

  T? getSetting<T>(String key, {T? defaultValue}) {
    return _settingsBox.get(key, defaultValue: defaultValue) as T?;
  }

  Future<void> setSetting(String key, dynamic value) async {
    await _settingsBox.put(key, value);
  }

  // ─── Chat Sessions ─────────────────────────────

  List<Map<dynamic, dynamic>> getAllSessions() {
    return _sessionsBox.values
        .map((v) => Map<dynamic, dynamic>.from(v))
        .toList();
  }

  Future<void> saveSession(String id, Map<String, dynamic> data) async {
    await _sessionsBox.put(id, data);
  }

  Future<void> deleteSession(String id) async {
    await _sessionsBox.delete(id);
    // Delete all messages for this session
    final keysToDelete = <dynamic>[];
    for (var key in _messagesBox.keys) {
      final msg = _messagesBox.get(key);
      if (msg is Map && msg['chatId'] == id) {
        keysToDelete.add(key);
      }
    }
    await _messagesBox.deleteAll(keysToDelete);
  }

  // ─── Chat Messages ─────────────────────────────

  List<Map<dynamic, dynamic>> getMessagesForChat(String chatId) {
    return _messagesBox.values
        .where((v) => v is Map && v['chatId'] == chatId)
        .map((v) => Map<dynamic, dynamic>.from(v))
        .toList();
  }

  Future<void> saveMessage(String id, Map<String, dynamic> data) async {
    await _messagesBox.put(id, data);
  }

  // ─── Tasks ─────────────────────────────────────

  List<Map<dynamic, dynamic>> getAllTasks() {
    return _tasksBox.values.map((v) => Map<dynamic, dynamic>.from(v)).toList();
  }

  Future<void> saveTask(String id, Map<String, dynamic> data) async {
    await _tasksBox.put(id, data);
  }

  Future<void> deleteTask(String id) async {
    await _tasksBox.delete(id);
  }

  // ─── Agent: session summaries + task runs (Phase 2/3) ──────────
  // Stored in the settings box as plain maps, keyed by id. Small
  // (one entry per session / run), read once per agent run.

  static const String _sessionSummaryPrefix = 'session_summary_';
  static const String _taskRunPrefix = 'task_run_';

  Map<String, dynamic>? getSessionSummary(String sessionId) {
    final value = _settingsBox.get('$_sessionSummaryPrefix$sessionId');
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  Future<void> saveSessionSummary(
    String sessionId,
    Map<String, dynamic> data,
  ) async {
    await _settingsBox.put('$_sessionSummaryPrefix$sessionId', data);
  }

  Future<void> deleteSessionSummary(String sessionId) async {
    await _settingsBox.delete('$_sessionSummaryPrefix$sessionId');
  }

  Map<String, dynamic>? getTaskRun(String id) {
    final value = _settingsBox.get('$_taskRunPrefix$id');
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  Future<void> saveTaskRun(String id, Map<String, dynamic> data) async {
    await _settingsBox.put('$_taskRunPrefix$id', data);
  }

  Future<void> deleteTaskRun(String id) async {
    await _settingsBox.delete('$_taskRunPrefix$id');
  }

  /// Recent task runs, newest first (for history; the Inspector only
  /// needs the active one, which lives in memory).
  List<Map<String, dynamic>> getRecentTaskRuns({int limit = 20}) {
    final runs = <Map<String, dynamic>>[];
    for (final key in _settingsBox.keys) {
      if (key is String && key.startsWith(_taskRunPrefix)) {
        final value = _settingsBox.get(key);
        if (value is Map) runs.add(Map<String, dynamic>.from(value));
      }
    }
    runs.sort((a, b) =>
        '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}'));
    return runs.length > limit ? runs.sublist(0, limit) : runs;
  }
}
