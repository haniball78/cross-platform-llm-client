/// Parsing the native screen snapshot (dumpScreen) on the Dart side.
///
/// The native service emits one line per visible node:
/// `label [left,top,right,bottom]` in dp, `*` right after the
/// bounds when clickable, then the class short name and any
/// `editable` / `focused` markers — e.g.
/// `Send [300,700,360,750]* Button`,
/// `Message [10,650,290,700] EditText editable focused`.
///
/// Pure Dart — no Flutter, no channels — so the format contract is
/// unit-testable on its own. The verify-after-action line reads the
/// top labels through here; the model reads the raw dump itself.
library;

/// One parsed snapshot line.
class ScreenNode {
  final String label;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final bool clickable;
  final String? className;
  final bool editable;
  final bool focused;
  final bool password;

  const ScreenNode({
    required this.label,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.clickable,
    this.className,
    this.editable = false,
    this.focused = false,
    this.password = false,
  });

  int get centerX => (left + right) ~/ 2;
  int get centerY => (top + bottom) ~/ 2;
}

/// Parser for the dumpScreen snapshot format.
class ScreenSnapshot {
  static final _linePattern = RegExp(
    r'^(.*) \[(-?\d+),(-?\d+),(-?\d+),(-?\d+)\](\*)?(?:\s+(\S+))?(.*)$',
  );

  /// Parses [dump] into nodes, skipping lines that do not match
  /// the format (a malformed line is dropped, never guessed at).
  static List<ScreenNode> parse(String dump) {
    final nodes = <ScreenNode>[];
    for (final raw in dump.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final match = _linePattern.firstMatch(line);
      if (match == null) continue;
      final markers = (match.group(8) ?? '').split(RegExp(r'\s+'));
      // A node with no class name puts its first marker where the
      // class would sit; read it as a marker, not a class.
      var className = match.group(7);
      if (className == 'editable' || className == 'focused' ||
          className == 'password') {
        markers.add(className!);
        className = null;
      }
      nodes.add(ScreenNode(
        label: match.group(1)!.trim(),
        left: int.parse(match.group(2)!),
        top: int.parse(match.group(3)!),
        right: int.parse(match.group(4)!),
        bottom: int.parse(match.group(5)!),
        clickable: match.group(6) == '*',
        className: className,
        editable: markers.contains('editable'),
        focused: markers.contains('focused'),
        password: markers.contains('password'),
      ));
    }
    return nodes;
  }

  /// The first [count] distinct labels on screen, for the compact
  /// verify-after-action line. Empty when the dump is empty or
  /// unreadable — the caller says so honestly instead of inventing
  /// a screen.
  static List<String> topLabels(String dump, {int count = 6}) {
    final labels = <String>[];
    for (final node in parse(dump)) {
      if (node.label.isEmpty || labels.contains(node.label)) continue;
      labels.add(node.label);
      if (labels.length >= count) break;
    }
    return labels;
  }
}
