/// Phase 5 — saved routines: a named phone task the user runs
/// with one word ("صباح", "morning") from chat or voice.
///
/// A routine is stored on the existing skills system (an
/// [AgentSkill] with `isRoutine`), so persistence, listing and
/// deletion ride the same Hive store — but a routine is a TASK,
/// not an instruction pack: it is never selected as a skill, and
/// running it expands to its task text and goes through the same
/// agent loop and the same brakes (prepareMessage approval,
/// dangerous-label gate, idle gate) as typing the task by hand.
///
/// Pure Dart — parsing and validation only, no Hive, no Flutter —
/// so every intent shape is unit-testable.
library;

import '../models/agent_skill.dart';

/// What a chat/voice message asks for, routine-wise.
sealed class RoutineIntent {
  const RoutineIntent();
}

/// Run the saved routine named [name] (already resolved).
class RunRoutineIntent extends RoutineIntent {
  final AgentSkill routine;
  const RunRoutineIntent(this.routine);
}

/// Save a new routine: one-word [name], [task] text/steps.
class SaveRoutineIntent extends RoutineIntent {
  final String name;
  final String task;
  const SaveRoutineIntent(this.name, this.task);
}

/// List the saved routines.
class ListRoutinesIntent extends RoutineIntent {
  const ListRoutinesIntent();
}

/// Delete the routine named [name] (already resolved).
class DeleteRoutineIntent extends RoutineIntent {
  final AgentSkill routine;
  const DeleteRoutineIntent(this.routine);
}

/// Routine name / intent rules.
class PhoneRoutines {
  /// A routine name is ONE word: letters/digits (Arabic or Latin),
  /// optionally joined by `-`/`_`, 2–30 characters, no spaces.
  /// One word is what makes "say the name, it runs" unambiguous.
  static bool isValidName(String name) {
    final n = name.trim();
    if (n.length < 2 || n.length > 30) return false;
    if (RegExp(r'\s').hasMatch(n)) return false;
    return RegExp(r'^[\p{L}\p{N}][\p{L}\p{N}_-]*$', unicode: true).hasMatch(n);
  }

  /// The saved routine called [name] (case-insensitive), or null.
  static AgentSkill? byName(String name, List<AgentSkill> routines) {
    final wanted = name.trim().toLowerCase();
    for (final r in routines) {
      if (r.name.trim().toLowerCase() == wanted) return r;
    }
    return null;
  }

  static String _stripPunct(String text) =>
      text.trim().replaceAll(RegExp(r'^[«"“”]+|[»"“”.,!؟?]+$'), '').trim();

  /// Parses [text] against the saved [routines]. Null when the
  /// message is not a routine command — ordinary chat must never
  /// be swallowed: a bare one-word message runs a routine ONLY
  /// when that exact word is a saved routine's name, and the
  /// verb forms only when they name a saved routine (save/list
  /// excepted: they create/show, so they cannot name one yet).
  static RoutineIntent? parse(String text, List<AgentSkill> routines) {
    final raw = text.trim();
    if (raw.isEmpty) return null;
    final lower = raw.toLowerCase();

    // List: exact phrases only.
    const listPhrases = {
      'الروتينات',
      'روتيناتي',
      'قائمة الروتينات',
      'اعرض الروتينات',
      'routines',
      'my routines',
      'list routines',
      'show routines',
    };
    if (listPhrases.contains(_stripPunct(lower))) {
      return const ListRoutinesIntent();
    }

    // Save: "احفظ روتين <name>: <task>" / "save routine <name>: <task>".
    final save = RegExp(
          r'^(?:احفظ|أنشئ|انشئ|اعمل)\s+روتين\s+(\S+)\s*[:：]\s*(.+)$',
          dotAll: true,
        ).firstMatch(raw) ??
        RegExp(
          r'^save\s+routine\s+(\S+)\s*[:：]\s*(.+)$',
          caseSensitive: false,
          dotAll: true,
        ).firstMatch(raw);
    if (save != null) {
      final name = _stripPunct(save.group(1)!);
      final task = save.group(2)!.trim();
      if (isValidName(name) && task.isNotEmpty) {
        return SaveRoutineIntent(name, task);
      }
      return null;
    }

    // Delete: "احذف روتين <name>" / "delete routine <name>".
    final del =
        RegExp(r'^(?:احذف|امسح)\s+(?:ال)?روتين\s+(\S+)$').firstMatch(raw) ??
            RegExp(r'^delete\s+routine\s+(\S+)$', caseSensitive: false)
                .firstMatch(raw);
    if (del != null) {
      final routine = byName(_stripPunct(del.group(1)!), routines);
      return routine == null ? null : DeleteRoutineIntent(routine);
    }

    // Run, verb form: "شغّل/شغل/نفذ/روتين <name>",
    // "run routine <name>" / "run <name>".
    final runVerb = RegExp(
          r'^(?:شغّل|شغل|نفّذ|نفذ|روتين)\s+(\S+)$',
        ).firstMatch(raw) ??
        RegExp(r'^run\s+(?:routine\s+)?(\S+)$', caseSensitive: false)
            .firstMatch(raw);
    if (runVerb != null) {
      final routine = byName(_stripPunct(runVerb.group(1)!), routines);
      return routine == null ? null : RunRoutineIntent(routine);
    }

    // Run, bare name: the whole message is the routine's name.
    final bare = byName(_stripPunct(raw), routines);
    if (bare != null && !RegExp(r'\s').hasMatch(_stripPunct(raw))) {
      return RunRoutineIntent(bare);
    }
    return null;
  }

  /// The task text a run expands to. The routine's own words are
  /// the user's saved instruction — they command exactly like a
  /// typed task, and every brake still applies downstream.
  static String expansionFor(AgentSkill routine) =>
      'شغّل الروتين المحفوظ «${routine.name}» / '
      'Run the saved routine "${routine.name}":\n'
      '${routine.instructions.trim()}';

  /// The deterministic list answer (Arabic first, English names
  /// kept as saved).
  static String listMessage(List<AgentSkill> routines) {
    if (routines.isEmpty) {
      return 'لا توجد روتينات محفوظة بعد. احفظ واحداً من '
          'الإعدادات ← المهارات ← الروتينات، أو قل: '
          '«احفظ روتين صباح: <المهمة>».\n'
          'No saved routines yet. Save one in Settings → Skills → '
          'Routines, or say "save routine morning: <task>".';
    }
    final lines = [
      for (final r in routines) '• ${r.name} — ${r.instructions.trim()}',
    ];
    return 'الروتينات المحفوظة (قل اسم الروتين لتشغيله):\n'
        '${lines.join('\n')}';
  }
}
