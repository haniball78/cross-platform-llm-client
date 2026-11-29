import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/app_log_service.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('app_log_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<AppLogService> freshLog() async {
    final log = AppLogService(logDirectory: tempDir);
    await log.init();
    return log;
  }

  test('entries survive a restart: write, reload, same entries', () async {
    final log = await freshLog();
    log.info('first info line');
    log.error('something broke', details: 'stack line 1\nstack line 2');
    log.warning('a warning');
    await log.flushPending();

    final file = File('${tempDir.path}/app-log.txt');
    expect(await file.exists(), isTrue);
    expect(await file.readAsLines(), hasLength(3));

    final reloaded = await freshLog();
    expect(reloaded.entries, hasLength(3));
    // Newest first.
    expect(reloaded.entries[0].level, 'WARNING');
    expect(reloaded.entries[0].message, 'a warning');
    expect(reloaded.entries[1].level, 'ERROR');
    expect(reloaded.entries[1].message, 'something broke');
    expect(reloaded.entries[1].details, 'stack line 1\nstack line 2');
    expect(reloaded.entries[2].level, 'INFO');
    expect(reloaded.entries[2].message, 'first info line');
  });

  test('file cap: only the newest 500 entries are kept', () async {
    final log = await freshLog();
    for (var i = 0; i < 650; i++) {
      log.info('entry $i');
    }
    await log.flushPending();

    final file = File('${tempDir.path}/app-log.txt');
    // Compaction runs async after the flush; wait for it to settle.
    var lines = await file.readAsLines();
    for (var attempt = 0;
        lines.length > AppLogService.maxFileEntries && attempt < 50;
        attempt++) {
      await Future.delayed(const Duration(milliseconds: 20));
      lines = await file.readAsLines();
    }
    expect(lines.length, lessThanOrEqualTo(AppLogService.maxFileEntries));
    expect(lines.length, greaterThan(0));
    // Newest entries survive; the oldest are gone.
    expect(lines.last, contains('entry 649'));
    expect(lines.first, isNot(contains('entry 0')));
  });

  test('secrets are redacted before they reach the file', () async {
    final log = await freshLog();
    log.error('call failed for sk-abcdefgh12345678xyz');
    await log.flushPending();

    final content = await File('${tempDir.path}/app-log.txt').readAsString();
    expect(content, contains('sk-[REDACTED]'));
    expect(content, isNot(contains('sk-abcdefgh12345678xyz')));
  });

  test('clear truncates the file, and the log stays empty on reload',
      () async {
    final log = await freshLog();
    log.error('before clear');
    await log.flushPending();
    expect(await File('${tempDir.path}/app-log.txt').readAsLines(),
        hasLength(1));

    await log.clear();
    expect(log.entries, isEmpty);
    final file = File('${tempDir.path}/app-log.txt');
    expect(await file.exists(), isTrue);
    expect(await file.readAsString(), isEmpty);

    final reloaded = await freshLog();
    expect(reloaded.entries, isEmpty);
  });

  test('corrupt lines in the file are skipped, valid ones still load',
      () async {
    final log = await freshLog();
    log.info('good line');
    await log.flushPending();
    final file = File('${tempDir.path}/app-log.txt');
    await file.writeAsString(
      'this is not json\n{"l": "INFO"}\n',
      mode: FileMode.append,
    );

    final reloaded = await freshLog();
    expect(reloaded.entries, hasLength(1));
    expect(reloaded.entries[0].message, 'good line');
  });

  test('init is idempotent and never throws on a missing directory',
      () async {
    final missing = Directory('${tempDir.path}/does-not-exist');
    final log = AppLogService(logDirectory: missing);
    await log.init();
    await log.init();
    log.error('works without a file');
    await log.flushPending();
    expect(log.entries, hasLength(1));
  });
}
