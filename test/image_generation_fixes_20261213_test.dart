import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/ffi/sd_ffi_bindings.dart';
import 'package:privatelm/services/sd_isolate_processor.dart';

void main() {
  group('base image first (2026-12-13 face-refine SIGSEGV)', () {
    test('base is persisted before refine runs', () async {
      final order = <String>[];
      final result = await persistBaseBeforeRefine<String>(
        base: 'base',
        onBaseImage: (base) async {
          order.add('persist:$base');
        },
        refine: () async {
          order.add('refine');
          return 'refined';
        },
      );
      expect(result, 'refined');
      expect(order, ['persist:base', 'refine']);
    });

    test('refine failure still leaves the persisted base', () async {
      final persisted = <String>[];
      await expectLater(
        persistBaseBeforeRefine<String>(
          base: 'base',
          onBaseImage: persisted.add,
          refine: () async => throw StateError('native refine died'),
        ),
        throwsStateError,
      );
      // The caller catches and returns the base; crucially it was
      // already handed to chat before refine started.
      expect(persisted, ['base']);
    });

    test('no callback still refines', () async {
      final result = await persistBaseBeforeRefine<int>(
        base: 1,
        onBaseImage: null,
        refine: () async => 2,
      );
      expect(result, 2);
    });
  });

  group('cancel plumbing', () {
    test('generate message carries the job id native cancel keys on', () {
      final msg = SdIsolateProcessor.buildGenerateMessage(
        prompt: 'a pony',
        jobId: 42,
        vaeTiling: true,
      );
      expect(msg['jobId'], 42);
      expect(msg['vaeTiling'], isTrue);
    });

    test('txt2img message defaults jobId 0 (no cancel target)', () {
      final msg = SdIsolateProcessor.buildGenerateMessage(prompt: 'x');
      expect(msg['jobId'], 0);
    });

    test('all-backend cancel with no job sends nowhere', () {
      // Job 0 is never a real generation; cancelling it must not
      // touch native libraries (and off-Android nothing loads).
      expect(SdFfiBindings.requestCancelAllBackends(0), 0);
      expect(SdFfiBindings.cancelRequestedFor(Backend.cpu, 0), isFalse);
    });
  });

  group('chat message update in place', () {
    test('copyWith keeps id/timestamp, replaces image', () {
      final ts = DateTime(2026, 12, 13, 1, 35);
      final base = ChatMessage(
        id: 'msg-1',
        chatId: 'chat-1',
        role: 'assistant',
        content: 'Here is your generated image:',
        imageBase64: 'base64-base',
        timestamp: ts,
      );
      final refined = base.copyWith(
        imageBase64: 'base64-refined',
        imageGenDurationMs: 1234,
      );
      expect(refined.id, 'msg-1');
      expect(refined.chatId, 'chat-1');
      expect(refined.timestamp, ts);
      expect(refined.imageBase64, 'base64-refined');
      expect(refined.imageGenDurationMs, 1234);
      expect(refined.content, base.content);
    });
  });

  test('base PNG bytes type is Uint8List end to end', () async {
    final seen = <int>[];
    final out = await persistBaseBeforeRefine<Uint8List>(
      base: Uint8List.fromList([1, 2, 3]),
      onBaseImage: (bytes) => seen.add(bytes.length),
      refine: () async => Uint8List.fromList([4, 5]),
    );
    expect(seen, [3]);
    expect(out, [4, 5]);
  });
}
