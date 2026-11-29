import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import '../core/redact.dart';
import 'crash_reporting_service.dart';

class AppLogEntry {
  final DateTime timestamp;
  final String level;
  final String message;
  final String? details;

  AppLogEntry({
    required this.level,
    required this.message,
    this.details,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  bool get isImportant => level == 'ERROR' || level == 'WARNING';

  String format() {
    final buffer = StringBuffer()
      ..write('[${timestamp.toIso8601String()}] ')
      ..write('$level: $message');
    if (details != null && details!.trim().isNotEmpty) {
      buffer.write('\n$details');
    }
    return buffer.toString();
  }

  Map<String, dynamic> toJson() => {
        't': timestamp.toIso8601String(),
        'l': level,
        'm': message,
        if (details != null) 'd': details,
      };

  static AppLogEntry? fromJson(Map<String, dynamic> json) {
    final level = json['l'];
    final message = json['m'];
    final timestamp = json['t'];
    if (level is! String || message is! String || timestamp is! String) {
      return null;
    }
    final parsed = DateTime.tryParse(timestamp);
    if (parsed == null) return null;
    final details = json['d'];
    return AppLogEntry(
      level: level,
      message: message,
      details: details is String ? details : null,
      timestamp: parsed,
    );
  }
}

/// The app's single log store — and now the app's own error log, not
/// just the Linux guest setup log.
///
/// Entries live in memory (newest first, capped) for the Logs view,
/// and are also appended to `app-log.txt` in the app's private files
/// dir so they survive a restart or a crash — exactly when the user
/// needs them. The file keeps the newest 500 entries; older lines are
/// dropped on compaction. Every entry is redacted before it is stored
/// or written, and details are capped so one huge stack trace or
/// guest dump cannot flood the file.
///
/// Writes are cheap: errors flush to disk at once, info/debug lines
/// are batched on a short timer. Nothing here ever throws — a
/// logging failure must never break the feature being logged.
class AppLogService extends GetxService {
  AppLogService({Directory? logDirectory}) : _logDirectory = logDirectory;

  static const _fileName = 'app-log.txt';

  /// Newest entries kept in the file. Memory keeps fewer (see below).
  static const maxFileEntries = 500;

  /// In-memory cap for the Logs view.
  static const maxMemoryEntries = 200;

  /// Per-entry caps: details (stack traces, guest output tails) are
  /// the only part that can get long.
  static const maxMessageChars = 500;
  static const maxDetailChars = 2000;

  final entries = <AppLogEntry>[].obs;

  final Directory? _logDirectory;
  File? _logFile;
  bool _initialized = false;

  final _pendingLines = <String>[];
  Timer? _flushTimer;
  int _fileLineCount = 0;
  bool _compacting = false;

  /// Loads the persisted entries back into memory. Safe to call more
  /// than once; later calls are no-ops. Never throws.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final dir = _logDirectory ?? await getApplicationDocumentsDirectory();
      _logFile = File('${dir.path}/$_fileName');
      if (!await _logFile!.exists()) return;
      final lines = await _logFile!.readAsLines();
      _fileLineCount = lines.length;
      // Oldest first in the file; entries is newest first.
      final parsed = <AppLogEntry>[];
      for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            final entry = AppLogEntry.fromJson(decoded);
            if (entry != null) parsed.add(entry);
          }
        } catch (_) {
          // One corrupt line must not lose the rest.
          continue;
        }
      }
      final kept = parsed.length > maxMemoryEntries
          ? parsed.sublist(parsed.length - maxMemoryEntries)
          : parsed;
      entries.addAll(kept.reversed);
    } catch (_) {
      // Logging must never break startup.
      _logFile = null;
    }
  }

  /// Writes any batched lines to disk now. Used by tests and on
  /// service close; normal callers never need it.
  Future<void> flushPending() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    // A flush may already be running (errors flush at once); wait for
    // it, then flush whatever is left so callers see durable lines.
    var waited = 0;
    while (_flushRunning && waited < 100) {
      await Future.delayed(const Duration(milliseconds: 5));
      waited++;
    }
    await _flush();
  }

  @override
  void onClose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    // Best effort: a pending batch must not be lost on close.
    unawaited(_flush());
    super.onClose();
  }

  void warning(String message, {Object? details}) {
    _add('WARNING', message, details);
  }

  void error(String message, {Object? details}) {
    _add('ERROR', message, details);
  }

  void info(String message, {Object? details}) {
    _add('INFO', message, details);
  }

  void debug(String message, {Object? details}) {
    _add('DEBUG', message, details);
  }

  void _add(String level, String rawMessage, Object? details) {
    // Error text can embed request URLs or headers; never keep keys in logs.
    final message = _truncate(redactSecrets(rawMessage), maxMessageChars);
    final detailText = details == null
        ? null
        : _truncate(redactSecrets('$details'), maxDetailChars);
    final entry = AppLogEntry(
      level: level,
      message: message,
      details: detailText,
    );
    entries.insert(0, entry);
    if (entries.length > maxMemoryEntries) {
      entries.removeRange(maxMemoryEntries, entries.length);
    }
    _persist(entry, urgent: level == 'ERROR' || level == 'WARNING');
    if ((level == 'ERROR' || level == 'WARNING') &&
        Get.isRegistered<CrashReportingService>()) {
      Get.find<CrashReportingService>().recordNonFatal(
        details ?? message,
        reason: message,
        extra: {'app_log_level': level},
      );
    }
  }

  String _truncate(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars)}[…truncated]';
  }

  void _persist(AppLogEntry entry, {required bool urgent}) {
    final file = _logFile;
    if (file == null) return;
    try {
      _pendingLines.add(jsonEncode(entry.toJson()));
    } catch (_) {
      return;
    }
    if (urgent) {
      unawaited(_flush());
      return;
    }
    _flushTimer ??= Timer(const Duration(milliseconds: 300), () {
      _flushTimer = null;
      unawaited(_flush());
    });
  }

  bool _flushRunning = false;

  /// Appends pending lines in ONE write at a time, serialised: two
  /// concurrent appends could interleave mid-line and corrupt the
  /// JSON, so a second flush waits for (or skips) a running one and
  /// the running flush loops until the queue is empty.
  Future<void> _flush() async {
    final file = _logFile;
    if (file == null || _flushRunning) return;
    _flushRunning = true;
    try {
      while (_pendingLines.isNotEmpty) {
        // Never append while a compaction rewrite is in flight — the
        // rewrite would silently drop the appended lines.
        var waited = 0;
        while (_compacting && waited < 5) {
          await Future.delayed(const Duration(milliseconds: 10));
          waited++;
        }
        if (_compacting) {
          // Still compacting: lines stay queued; compaction re-flushes
          // when it finishes (see _compact).
          return;
        }
        final lines = List<String>.from(_pendingLines);
        _pendingLines.clear();
        try {
          await file.writeAsString(
            '${lines.join('\n')}\n',
            mode: FileMode.append,
            flush: true,
          );
          _fileLineCount += lines.length;
        } catch (_) {
          // Disk failures are silent: the in-memory log still works.
          return;
        }
      }
      if (_fileLineCount > maxFileEntries + 100 && !_compacting) {
        unawaited(_compact());
      }
    } finally {
      _flushRunning = false;
    }
  }

  /// Keeps only the newest [maxFileEntries] lines. Runs rarely
  /// (only once the file grows 100 lines past the cap).
  Future<void> _compact() async {
    final file = _logFile;
    if (file == null || _compacting) return;
    _compacting = true;
    try {
      final lines = await file.readAsLines();
      if (lines.length <= maxFileEntries) {
        _fileLineCount = lines.length;
        return;
      }
      final kept = lines.sublist(lines.length - maxFileEntries);
      await file.writeAsString('${kept.join('\n')}\n', flush: true);
      _fileLineCount = kept.length;
    } catch (_) {
      // Keep the old file rather than risk truncating it mid-write.
    } finally {
      _compacting = false;
      // Lines queued while compacting were held back; flush them now.
      if (_pendingLines.isNotEmpty) unawaited(_flush());
    }
  }

  List<AppLogEntry> get importantEntries =>
      entries.where((entry) => entry.isImportant).toList();

  String get shareText {
    final selected = importantEntries.isEmpty ? entries : importantEntries;
    return selected.map((entry) => entry.format()).join('\n\n');
  }

  Future<void> copyImportantLogs() async {
    await Clipboard.setData(ClipboardData(text: shareText));
  }

  /// Clears the in-memory entries and truncates the persisted file,
  /// so a cleared log stays cleared after a restart.
  Future<void> clear() async {
    entries.clear();
    _pendingLines.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    final file = _logFile;
    if (file == null) return;
    try {
      if (await file.exists()) await file.writeAsString('', flush: true);
      _fileLineCount = 0;
    } catch (_) {
      // A stale file is harmless: init() skips unreadable lines.
    }
  }
}
