import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/guest_paths.dart';

void main() {
  group('GuestPaths.normalize', () {
    test('relative paths live under /home/agent', () {
      expect(GuestPaths.normalize('notes.md'), '/home/agent/notes.md');
      expect(GuestPaths.normalize('a/b/c.txt'), '/home/agent/a/b/c.txt');
    });

    test('absolute paths pass through', () {
      expect(GuestPaths.normalize('/phone/notes.md'), '/phone/notes.md');
      expect(GuestPaths.normalize('/sdcard/x'), '/sdcard/x');
      expect(GuestPaths.normalize('/shared'), '/shared');
    });

    test('dot segments collapse', () {
      expect(GuestPaths.normalize('/home/agent/./a'), '/home/agent/a');
      expect(GuestPaths.normalize('a/./b'), '/home/agent/a/b');
    });

    test('dot-dot stays inside the guest', () {
      expect(GuestPaths.normalize('/home/agent/a/../b'), '/home/agent/b');
      expect(GuestPaths.normalize('a/../b'), '/home/agent/b');
    });

    test('escaping the guest root is rejected', () {
      expect(GuestPaths.normalize('/..'), '');
      expect(GuestPaths.normalize('/home/../../etc/passwd'), '');
      expect(GuestPaths.normalize('/home/agent/../../../etc'), '');
      // Two levels up from /home/agent lands at /, still inside.
      expect(GuestPaths.normalize('../../etc/passwd'), '/etc/passwd');
    });

    test('empty path means the agent home', () {
      expect(GuestPaths.normalize(''), '/home/agent');
    });
  });

  group('GuestPaths.isWriteAllowed', () {
    test('writes allowed under the four roots', () {
      expect(GuestPaths.isWriteAllowed('/home/agent/x.txt'), isTrue);
      expect(GuestPaths.isWriteAllowed('/phone/x.txt'), isTrue);
      expect(GuestPaths.isWriteAllowed('/sdcard/x.txt'), isTrue);
      expect(GuestPaths.isWriteAllowed('/shared/x.txt'), isTrue);
      expect(GuestPaths.isWriteAllowed('relative.txt'), isTrue);
    });

    test('writes outside the roots are refused', () {
      expect(GuestPaths.isWriteAllowed('/etc/passwd'), isFalse);
      expect(GuestPaths.isWriteAllowed('/usr/bin/x'), isFalse);
      expect(GuestPaths.isWriteAllowed('/home/other'), isFalse);
      expect(GuestPaths.isWriteAllowed('/phonex/x'), isFalse);
    });
  });
}
