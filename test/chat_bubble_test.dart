import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/theme.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/widgets/chat_bubble.dart';

/// Device-test warts 2026-12-12: the user bubble rendered pale gray
/// (a hard-coded fill ignoring the accent tokens) and the plan card
/// icon kept the old purple accent. These tests pin the bubble to
/// the deep-green accent with onAccent text in both modes, the plan
/// icon to the same accent, and the chip theme label colours (the
/// skill editor's unselected category labels were white on white).
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('chat_bubble_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return dir.path;
        }
        return null;
      },
    );
    // Seed the google_fonts cache like the view tests do.
    final iconBytes =
        (await rootBundle.load('fonts/MaterialIcons-Regular.otf'))
            .buffer
            .asUint8List();
    const fontHashes = <String, String>{
      'regular':
          'ecdb53099b1a68cd24c6900ea5beeafec81bd3c8cb9d0f3c51b9986583ba3982',
      '500':
          '492dec3bc33255f9d81bd5fb18704ad72f96f9b9318e4171bc9f9be9dd4bf44b',
      '600':
          'd7ba633bab7f40576e539a7e934a1301d7618dceea59c743de477c2c493462fc',
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }
  });

  tearDown(() async {
    await dir.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
  });

  ChatMessage message(String role, String content) => ChatMessage(
        id: 'm1',
        chatId: 'c1',
        role: role,
        content: content,
      );

  Future<void> pumpBubble(
      WidgetTester tester, ChatMessage msg, ThemeData theme) async {
    await tester.pumpWidget(MaterialApp(
      theme: theme,
      home: Scaffold(body: ChatBubble(message: msg)),
    ));
    await tester.pumpAndSettle();
  }

  BoxDecoration bubbleDecoration(WidgetTester tester, Color fill) {
    final containers = tester.widgetList<Container>(find.byType(Container));
    for (final c in containers) {
      final d = c.decoration;
      if (d is BoxDecoration && d.color == fill) return d;
    }
    fail('no container with fill $fill');
  }

  testWidgets('user bubble is deep green with onAccent text, light',
      (tester) async {
    await pumpBubble(
        tester, message('user', 'hello there'), AppTheme.lightTheme);

    final decoration = bubbleDecoration(tester, const Color(0xFF1D5C43));
    // Asymmetric corner: one corner smaller.
    final radius = decoration.borderRadius! as BorderRadius;
    expect(radius.bottomRight, const Radius.circular(6));
    expect(radius.topLeft, const Radius.circular(22));

    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.style!.color, Colors.white);
  });

  testWidgets('user bubble is green accent with dark onAccent text, dark',
      (tester) async {
    await pumpBubble(
        tester, message('user', 'hello there'), AppTheme.darkTheme);

    bubbleDecoration(tester, const Color(0xFF3FA37A));
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.style!.color, const Color(0xFF0B1710));
  });

  testWidgets('plan card icon uses the green accent, not purple',
      (tester) async {
    await pumpBubble(
      tester,
      message('assistant', 'Plan (2 steps):\n1. Check the logs\n2. Fix it'),
      AppTheme.lightTheme,
    );

    final icon = tester.widget<Icon>(find.byIcon(Icons.list_alt_rounded));
    expect(icon.color, const Color(0xFF1D5C43));
    expect(find.text('Plan'), findsOneWidget);
  });

  test('chip theme labels are readable in both modes', () {
    final light = AppTheme.lightTheme.chipTheme;
    expect(light.labelStyle!.color, const Color(0xFF1A1F1C));
    expect(light.secondaryLabelStyle!.color, const Color(0xFF1D5C43));
    expect(light.checkmarkColor, const Color(0xFF1D5C43));
    expect(light.selectedColor, const Color(0xFFE0EBE2));
    expect(light.backgroundColor, Colors.white);

    final dark = AppTheme.darkTheme.chipTheme;
    expect(dark.labelStyle!.color, const Color(0xFFEDEBE4));
    expect(dark.secondaryLabelStyle!.color, const Color(0xFF3FA37A));
    expect(dark.checkmarkColor, const Color(0xFF3FA37A));
    expect(dark.selectedColor, const Color(0xFF22362B));
  });
}
