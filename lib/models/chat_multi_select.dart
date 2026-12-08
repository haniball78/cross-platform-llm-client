/// Selection state for multi-delete in the chat list (S9).
///
/// Pure state machine, no Flutter dependency: the drawer owns one
/// instance and drives it from taps. "Select all" takes the ids the
/// drawer currently shows (after the search filter), so it selects
/// what the user sees — never hidden chats.
class ChatMultiSelect {
  bool _selecting = false;
  final _selected = <String>{};

  /// Whether the list is in selection mode.
  bool get isSelecting => _selecting;

  /// The selected chat ids. A mutable copy: callers can change the
  /// copy freely, the state itself is untouched.
  Set<String> get selected => Set.of(_selected);

  /// How many chats are selected.
  int get count => _selected.length;

  bool isSelected(String id) => _selected.contains(id);

  /// Enter selection mode with an empty selection.
  void enter() {
    _selecting = true;
    _selected.clear();
  }

  /// Leave selection mode and drop the selection.
  void exit() {
    _selecting = false;
    _selected.clear();
  }

  /// Toggle one chat. No-op outside selection mode.
  void toggle(String id) {
    if (!_selecting) return;
    if (!_selected.remove(id)) _selected.add(id);
  }

  /// Select every id currently visible. No-op outside selection mode.
  void selectAll(Iterable<String> visibleIds) {
    if (!_selecting) return;
    _selected.addAll(visibleIds);
  }

  /// Clear the selection, staying in selection mode.
  void deselectAll() => _selected.clear();

  /// Whether every visible id is selected. False when there is
  /// nothing visible, or outside selection mode.
  bool isAllSelected(Iterable<String> visibleIds) {
    if (!_selecting) return false;
    final visible = visibleIds.toSet();
    return visible.isNotEmpty && _selected.containsAll(visible);
  }
}
