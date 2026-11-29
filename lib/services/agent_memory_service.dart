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
/// The toggle gates everything: when off, nothing is injected into the
/// prompt and the `remember` tool is rejected. Stored facts are kept
/// when the toggle is off, so turning it back on restores them.
class AgentMemoryService extends GetxService {
  final facts = <String>[].obs;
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
    if (stored != null) {
      facts.assignAll(stored.whereType<String>());
    }
  }

  Future<void> setEnabled(bool value) async {
    enabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyAgentMemoryEnabled, value);
  }

  /// Saves [fact]; returns true when it was stored, false when it was
  /// empty, too long, or already remembered.
  Future<bool> remember(String fact) async {
    final next = AgentMemoryStore.addFact(facts.toList(), fact);
    if (next.length == facts.length) return false;
    facts.assignAll(next);
    await _persist();
    return true;
  }

  Future<void> removeAt(int index) async {
    final next = AgentMemoryStore.removeAt(facts.toList(), index);
    if (next.length == facts.length) return;
    facts.assignAll(next);
    await _persist();
  }

  Future<void> clearAll() async {
    if (facts.isEmpty) return;
    facts.clear();
    await _persist();
  }

  Future<void> _persist() async {
    await Get.find<HiveService>().setSetting(
      AppConstants.keyAgentMemoryFacts,
      facts.toList(),
    );
  }
}
