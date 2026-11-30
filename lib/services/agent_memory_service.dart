/// Agent memory: short facts the agent remembers across chats.
///
/// Stored in Hive as a plain list of strings (see [AgentMemoryService]).
/// Facts are short, plain text; secrets are masked before anything is
/// stored (see [redactSecrets]). Pure helpers live here so they can be
/// unit-tested without Hive or GetX.
library;

import 'package:get/get.dart';

import '../core/constants.dart';
import '../core/redact.dart';
import 'hive_service.dart';
import 'memory_facts.dart';

class AgentMemoryStore {
  /// Max facts kept; the oldest drops off when the cap is reached.
  static const int maxFacts = 50;

  /// Max characters per fact.
  static const int maxFactLength = 200;

  /// Adds [fact] to [facts] and returns the new list, or the list
  /// unchanged when the fact is empty, too long, or already stored
  /// (case-insensitive). The stored copy is secret-masked.
  static List<String> addFact(List<String> facts, String fact) {
    final clean = redactSecrets(fact.trim());
    if (clean.isEmpty || clean.length > maxFactLength) return facts;
    final lower = clean.toLowerCase();
    if (facts.any((f) => f.toLowerCase() == lower)) return facts;
    final next = List<String>.from(facts)..add(clean);
    while (next.length > maxFacts) {
      next.removeAt(0);
    }
    return next;
  }

  /// Removes the fact at [index], or returns the list unchanged.
  static List<String> removeAt(List<String> facts, int index) {
    if (index < 0 || index >= facts.length) return facts;
    final next = List<String>.from(facts)..removeAt(index);
    return next;
  }

  /// The "What you remember" block injected into the agent's system
  /// prompt, or '' when there is nothing to remember.
  static String memorySection(List<String> facts) {
    if (facts.isEmpty) return '';
    final buffer = StringBuffer('What you remember:\n');
    for (final fact in facts) {
      buffer.writeln('- $fact');
    }
    return buffer.toString().trim();
  }
}

/// Hive-backed agent memory: facts the agent remembers across chats.
///
/// Phase 2: facts are structured ([MemoryFact] — type, scope,
/// importance, lastUsedAt) and stored as a list of maps under the
/// same Hive key. Old installs stored plain strings; [onInit]
/// migrates them losslessly (every stored string survives, with
/// defaults). The plain-text [facts] list is kept in sync for the
/// Settings UI and for the full-injection fallback.
///
/// The toggle gates everything: when off, nothing is injected into
/// the prompt and the `remember` tool is rejected. Stored facts are
/// kept when the toggle is off, so turning it back on restores them.
class AgentMemoryService extends GetxService {
  final facts = <String>[].obs;

  /// Structured facts, same order as [facts].
  final factObjects = <MemoryFact>[].obs;

  final enabled = true.obs;

  @override
  void onInit() {
    super.onInit();
    final hive = Get.find<HiveService>();
    enabled.value = hive.getSetting<bool>(
          AppConstants.keyAgentMemoryEnabled,
          defaultValue: true,
        ) ??
        true;
    final stored = hive.getSetting<List<dynamic>>(
      AppConstants.keyAgentMemoryFacts,
    );
    // Lossless migration: legacy List<String> and new List<Map> both
    // land as structured facts; nothing stored is ever dropped here.
    factObjects.assignAll(MemoryFactStore.migrate(stored));
    facts.assignAll(MemoryFactStore.toStringList(factObjects));
  }

  Future<void> setEnabled(bool value) async {
    enabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyAgentMemoryEnabled, value);
  }

  /// Saves [fact]; returns true when it was stored, false when it was
  /// empty, too long, or already remembered.
  Future<bool> remember(
    String fact, {
    MemoryFactType type = MemoryFactType.preference,
    MemoryFactScope scope = MemoryFactScope.global,
    MemoryFactImportance importance = MemoryFactImportance.medium,
  }) async {
    final next = MemoryFactStore.addFact(
      factObjects.toList(),
      fact,
      type: type,
      scope: scope,
      importance: importance,
    );
    if (next.length == factObjects.length) return false;
    factObjects.assignAll(next);
    facts.assignAll(MemoryFactStore.toStringList(next));
    await _persist();
    return true;
  }

  Future<void> removeAt(int index) async {
    final next = MemoryFactStore.removeAt(factObjects.toList(), index);
    if (next.length == factObjects.length) return;
    factObjects.assignAll(next);
    facts.assignAll(MemoryFactStore.toStringList(next));
    await _persist();
  }

  Future<void> clearAll() async {
    if (factObjects.isEmpty) return;
    factObjects.clear();
    facts.clear();
    await _persist();
  }

  /// Selective retrieval (Phase 2): at most 7 facts, ranked by scope
  /// + recency + importance + keyword match against [query]. The
  /// selected facts are marked as used (lastUsedAt refreshed) and
  /// persisted. Returns their texts, in rank order — or [] when there
  /// is nothing to remember (the caller then falls back to the full
  /// injection path).
  Future<List<String>> selectForPrompt(String query) async {
    if (!enabled.value || factObjects.isEmpty) return [];
    final selected = MemoryFactStore.selectFacts(
      factObjects.toList(),
      query,
    );
    if (selected.isEmpty) return [];
    final touched = MemoryFactStore.touch(
      factObjects.toList(),
      selected.map((f) => f.id).toSet(),
    );
    factObjects.assignAll(touched);
    await _persist();
    return selected.map((f) => f.text).toList();
  }

  // ── Session summaries (Phase 2) ─────────────────────────────────
  // Live per-session summaries, stored in Hive per session id and
  // updated incrementally (delta) at the end of an agent run — never
  // rebuilt from the full history, never by a model call.

  /// The stored summary for [sessionId], or null when none exists.
  SessionSummary? loadSummary(String sessionId) {
    if (!Get.isRegistered<HiveService>()) return null;
    final raw = Get.find<HiveService>().getSessionSummary(sessionId);
    if (raw == null) return null;
    return SessionSummary.fromMap(raw);
  }

  /// One-paragraph summary text for the prompt, or '' when the
  /// session has no summary yet.
  String summaryTextFor(String sessionId) {
    return loadSummary(sessionId)?.render() ?? '';
  }

  /// Applies the delta from the run that just ended and persists it.
  /// [recentTurns] are the loop's working messages; [completedSteps]
  /// / [failedSteps] are the plan step texts that finished / failed.
  /// Returns the new summary.
  Future<SessionSummary> updateSummary({
    required String sessionId,
    required List<Map<String, String>> recentTurns,
    List<String> completedSteps = const [],
    List<String> failedSteps = const [],
  }) async {
    final next = SessionSummaryBuilder.update(
      loadSummary(sessionId),
      sessionId: sessionId,
      recentTurns: recentTurns,
      completedSteps: completedSteps,
      failedSteps: failedSteps,
    );
    await Get.find<HiveService>()
        .saveSessionSummary(sessionId, next.toMap());
    return next;
  }

  Future<void> _persist() async {
    await Get.find<HiveService>().setSetting(
      AppConstants.keyAgentMemoryFacts,
      factObjects.map((f) => f.toMap()).toList(),
    );
  }
}
