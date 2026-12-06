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

/// Explicit "remember this" triggers, longest first so "remember that"
/// wins over bare "remember". Matching is case-insensitive; Arabic
/// triggers have no case. Kept small and explicit on purpose.
const _rememberTriggers = <String>[
  'remember that',
  'remember this',
  "don't forget",
  'dont forget',
  'keep in mind',
  'note that',
  'remember',
  // Arabic.
  'تذكر أن',
  'تذكر',
  'تذكري أن',
  'تذكري',
  'احفظ أن',
  'احفظ',
  'لا تنسى أن',
  'لا تنسى',
  'لا تنسي أن',
  'لا تنسي',
];

/// Openings that make a message a RECALL question, not a save request.
/// The trailing-'?' check below catches the punctuated form; these
/// catch the unpunctuated one ("do you remember my test animal").
const _recallQuestionPrefixes = <String>[
  'do you remember',
  'can you remember',
  'did you remember',
  'do you recall',
  'can you recall',
  'هل تذكر',
  'هل تتذكر',
  'هل تذكري',
];

/// Arabic diacritics (tashkeel) — stripped before matching so "تذكّر"
/// matches the plain "تذكر" trigger. The stored fact keeps the
/// stripped form; diacritics carry no meaning for recall.
String _stripTashkeel(String text) =>
    text.replaceAll(RegExp(r'[\u064B-\u0652\u0670]'), '');

/// Extracts the fact from an explicit "remember this" request, or null
/// when [text] is not one.
///
/// The agent loop only learns a fact when the model calls the `remember`
/// tool — and it often answers a plain "Remember …" in prose instead,
/// so nothing is ever saved. This helper is the deterministic side of
/// the fix: the app saves the fact itself, independent of the model and
/// the brain. It only fires on an explicit request to remember:
/// questions ("do you remember …?") are recall, and "remember to
/// <verb>" is a reminder, not a fact — both return null. The trigger
/// phrasing and leading punctuation are stripped; the remaining fact
/// must be non-empty. Length / duplicate limits stay with
/// [AgentMemoryService.remember] — this helper just extracts.
String? extractRememberRequest(String text) {
  final trimmed = _stripTashkeel(text).trim();
  if (trimmed.isEmpty) return null;
  // A question is a recall request, never a save.
  if (trimmed.endsWith('?') || trimmed.endsWith('؟')) return null;
  var lower = trimmed.toLowerCase();
  // A politeness wrapper does not change the request.
  const please = 'please ';
  var offset = 0;
  if (lower.startsWith(please)) offset = please.length;
  final body = trimmed.substring(offset);
  lower = lower.substring(offset);
  for (final prefix in _recallQuestionPrefixes) {
    if (lower.startsWith(prefix)) return null;
  }
  for (final trigger in _rememberTriggers) {
    if (!lower.startsWith(trigger)) continue;
    final rest = lower.substring(trigger.length);
    // The trigger must end at a word boundary ("rememberme" is not
    // a request), and something must follow it.
    if (rest.isNotEmpty &&
        !rest.startsWith(' ') &&
        !rest.startsWith(':') &&
        !rest.startsWith('،') &&
        !rest.startsWith(',')) {
      continue;
    }
    var fact = body.substring(trigger.length).trim();
    // Strip a leftover "that"/"أن" after a bare trigger ("keep in
    // mind that X") and leading punctuation ("remember: X").
    fact = fact
        .replaceFirst(RegExp(r'^[\s:،,\-–—]+'), '')
        .replaceFirst(RegExp(r'^(that|أن)\s+'), '')
        .trim();
    if (fact.isEmpty) return null;
    // "remember to <verb>" / "don't forget to <verb>" is a reminder,
    // not a fact to store.
    if (RegExp(r'^to(\s|$)').hasMatch(fact.toLowerCase())) return null;
    return fact;
  }
  return null;
}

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
    String? spaceId,
    String? botId,
  }) async {
    final next = MemoryFactStore.addFact(
      factObjects.toList(),
      fact,
      type: type,
      scope: scope,
      importance: importance,
      spaceId: spaceId,
      botId: botId,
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
