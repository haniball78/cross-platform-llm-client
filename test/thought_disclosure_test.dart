import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/widgets/thought_disclosure.dart';

/// Thinking must be compact, live, and expandable: collapsed by
/// default even while thinking, a one-line live preview snippet
/// (the last meaningful line of the current thought) under the
/// header, and a tap to expand the full thought and tap again to
/// collapse. The full thought is never deleted — it stays behind
/// the toggle.

void main() {
  Future<void> pumpThought(
    WidgetTester tester, {
    required String thought,
    bool isThinking = false,
    int? durationSeconds,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ThoughtDisclosure(
              thought: thought,
              isThinking: isThinking,
              durationSeconds: durationSeconds,
              styleSheet: MarkdownStyleSheet(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The SizeTransition's factor is the ground truth for visible vs
  /// hidden: the full thought stays in the tree (zero height) even
  /// when collapsed, so findsNothing on its text would be wrong.
  double sizeFactorValue(WidgetTester tester) {
    final transition =
        tester.widget<SizeTransition>(find.byType(SizeTransition));
    return transition.sizeFactor.value;
  }

  testWidgets('while thinking, only the snippet line is visible and '
      'the full thought stays collapsed', (tester) async {
    await pumpThought(
      tester,
      thought: 'Checking the files\nListing /home/agent',
      isThinking: true,
    );
    // The spinner + "Thinking…" label are there.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('Thinking'), findsOneWidget);
    // The preview shows the LAST meaningful line, one line only.
    expect(find.text('Listing /home/agent'), findsOneWidget);
    // The full thought is collapsed, not expanded.
    expect(sizeFactorValue(tester), 0.0);
    // The snippet disappears once expanded (checked in the tap test);
    // here it must still be the only thought text shown.
    expect(find.text('Checking the files'), findsNothing);
  });

  testWidgets('when the thought advances to a new stage, the snippet '
      'updates to the new last line', (tester) async {
    await pumpThought(
      tester,
      thought: 'Stage one\nChecking files',
      isThinking: true,
    );
    expect(find.text('Checking files'), findsOneWidget);

    await pumpThought(
      tester,
      thought: 'Stage one\nChecking files\nStage two\nWriting the file',
      isThinking: true,
    );
    expect(find.text('Writing the file'), findsOneWidget);
    expect(find.text('Checking files'), findsNothing);
    // Still collapsed — the update never auto-expands.
    expect(sizeFactorValue(tester), 0.0);
  });

  testWidgets('tapping expands to the full thought and tapping again '
      'collapses', (tester) async {
    await pumpThought(
      tester,
      thought: 'Checking the files\nListing /home/agent',
      isThinking: true,
    );
    expect(sizeFactorValue(tester), 0.0);
    expect(find.text('Listing /home/agent'), findsOneWidget);

    await tester.tap(find.byType(InkWell));
    // pumpAndSettle would hang on the live 1-second timer, so pump
    // past the 250 ms expand animation instead: one pump to process
    // the tap, then one to advance the animation.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(sizeFactorValue(tester), 1.0);
    // Expanded: the snippet hides, the full thought is shown.
    expect(find.text('Listing /home/agent'), findsNothing);

    await tester.tap(find.byType(InkWell));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(sizeFactorValue(tester), 0.0);
    expect(find.text('Listing /home/agent'), findsOneWidget);
  });

  testWidgets('when done, the label shows the duration and the '
      'snippet stays expandable', (tester) async {
    await pumpThought(
      tester,
      thought: 'First step\nDone checking',
      isThinking: false,
      durationSeconds: 6,
    );
    expect(find.textContaining('Thought for 6s'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Done checking'), findsOneWidget);
    expect(sizeFactorValue(tester), 0.0);

    await tester.tap(find.byType(InkWell));
    await tester.pumpAndSettle();
    expect(sizeFactorValue(tester), 1.0);
  });
}
