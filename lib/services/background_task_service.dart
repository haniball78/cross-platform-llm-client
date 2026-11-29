import 'dart:async';
import 'dart:io';

import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/constants.dart';
import 'agent_service.dart';
import 'app_log_service.dart';
import 'background_job.dart';
import 'hive_service.dart';
import 'local_image_service.dart';

/// Background agent tasks: guest shell commands that keep running
/// while the app is backgrounded.
///
/// Jobs run one at a time in the guest bash session (the same session
/// the chat guestShell tool uses), on the main isolate. The existing
/// flutter_background_service foreground service — the same one image
/// generation uses — holds the wake lock and shows the persistent
/// notification; this service only starts it, feeds it progress
/// events, and stops it when idle. No second service is created.
///
/// Turning the toggle off cancels queued jobs, interrupts the running
/// job, and stops the service (unless image generation is using it).
class BackgroundTaskService extends GetxService {
  final jobs = <BackgroundJob>[].obs;
  final enabled = false.obs;

  var _pumping = false;
  var _counter = 0;
  final _cancelRequested = <String>{};

  @override
  void onInit() {
    super.onInit();
    final hive = Get.find<HiveService>();
    enabled.value = hive.getSetting<bool>(
          AppConstants.keyBackgroundTasksEnabled,
          defaultValue: false,
        ) ??
        false;
    final stored =
        hive.getSetting<List<dynamic>>(AppConstants.keyBackgroundJobs);
    if (stored != null) {
      jobs.assignAll(stored
          .whereType<Map>()
          .map(BackgroundJob.fromMap)
          .where((j) => j.id.isNotEmpty && j.command.isNotEmpty));
    }
    if (enabled.value) unawaited(_pump());
  }

  Future<void> setEnabled(bool value) async {
    enabled.value = value;
    await Get.find<HiveService>()
        .setSetting(AppConstants.keyBackgroundTasksEnabled, value);
    if (value) {
      try {
        await Permission.notification.request();
      } catch (_) {}
      unawaited(_pump());
      return;
    }
    // Off: cancel everything queued, interrupt the running job, and
    // stop the service when nothing else needs it.
    var changed = false;
    for (var i = 0; i < jobs.length; i++) {
      final job = jobs[i];
      if (job.isQueued) {
        jobs[i] = job.copyWith(
          status: BackgroundJob.failed,
          outputTail: '[cancelled by user]',
          finishedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        changed = true;
      } else if (job.isRunning) {
        _cancelRequested.add(job.id);
        unawaited(_interruptGuest());
      }
    }
    if (changed) await _persist();
    await _stopServiceIfIdle();
  }

  /// Enqueues [command] as a background job. Returns the job id, or
  /// null when the toggle is off, the guest is not ready, or the
  /// command is empty.
  Future<String?> enqueue(String command) async {
    final clean = command.trim();
    if (!enabled.value || clean.isEmpty) return null;
    if (!Get.isRegistered<AgentService>() ||
        !Get.find<AgentService>().guestReady) {
      return null;
    }
    _counter++;
    final id =
        '${DateTime.now().millisecondsSinceEpoch}-$_counter';
    jobs.add(BackgroundJob(
      id: id,
      command: clean,
      status: BackgroundJob.queued,
    ));
    await _persist();
    unawaited(_pump());
    return id;
  }

  /// Cancels a queued job at once; a running job is interrupted and
  /// marked failed when its command returns.
  Future<void> cancelJob(String id) async {
    for (var i = 0; i < jobs.length; i++) {
      final job = jobs[i];
      if (job.id != id) continue;
      if (job.isQueued) {
        jobs[i] = job.copyWith(
          status: BackgroundJob.failed,
          outputTail: '[cancelled by user]',
          finishedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        await _persist();
      } else if (job.isRunning) {
        _cancelRequested.add(id);
        await _interruptGuest();
      }
      return;
    }
  }

  Future<void> clearFinished() async {
    jobs.removeWhere((j) => j.isFinished);
    await _persist();
  }

  Future<void> _pump() async {
    if (_pumping || !enabled.value) return;
    _pumping = true;
    try {
      while (enabled.value) {
        final next = jobs.firstWhereOrNull((j) => j.isQueued);
        if (next == null) break;
        await _runJob(next);
      }
    } finally {
      _pumping = false;
      await _stopServiceIfIdle();
    }
  }

  Future<void> _runJob(BackgroundJob job) async {
    final index = jobs.indexWhere((j) => j.id == job.id);
    if (index < 0) return;
    jobs[index] = job.copyWith(
      status: BackgroundJob.running,
      startedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persist();
    await _ensureServiceRunning();
    _notify('Running: ${job.command}');
    final agent = Get.find<AgentService>();
    final out = await agent.guestShell(job.command, timeout: 120);
    final cancelled = _cancelRequested.remove(job.id) ||
        out.startsWith('error: command cancelled');
    final now = DateTime.now().millisecondsSinceEpoch;
    final at = jobs.indexWhere((j) => j.id == job.id);
    if (at < 0) return;
    final current = jobs[at];
    if (cancelled) {
      jobs[at] = current.copyWith(
        status: BackgroundJob.failed,
        outputTail: '[cancelled by user]',
        finishedAtMs: now,
      );
    } else if (out.startsWith('error:')) {
      jobs[at] = current.copyWith(
        status: BackgroundJob.failed,
        outputTail: BackgroundJob.truncateTail(out),
        finishedAtMs: now,
      );
    } else {
      final firstLine = out.split('\n').first.trim();
      final exitCode =
          int.tryParse(firstLine.replaceFirst('exit=', ''));
      final tail = out.contains('\n')
          ? out.substring(out.indexOf('\n') + 1)
          : '';
      jobs[at] = current.copyWith(
        status: exitCode == 0 ? BackgroundJob.done : BackgroundJob.failed,
        exitCode: exitCode,
        outputTail: BackgroundJob.truncateTail(tail.trim()),
        finishedAtMs: now,
      );
    }
    await _persist();
    if (Get.isRegistered<AppLogService>()) {
      Get.find<AppLogService>().info(
        'Background job ${jobs[at].status}: ${job.command}',
      );
    }
  }

  Future<void> _ensureServiceRunning() async {
    if (!Platform.isAndroid) return;
    try {
      final service = FlutterBackgroundService();
      if (!await service.isRunning()) {
        await service.startService();
      }
    } catch (_) {}
  }

  void _notify(String content) {
    if (!Platform.isAndroid) return;
    try {
      FlutterBackgroundService().invoke('taskProgress', {'content': content});
    } catch (_) {}
  }

  Future<void> _interruptGuest() async {
    try {
      if (Get.isRegistered<AgentService>()) {
        await Get.find<AgentService>().interruptGuest();
      }
    } catch (_) {}
  }

  /// Stops the shared foreground service when no job needs it and
  /// image generation is not using it either.
  Future<void> _stopServiceIfIdle() async {
    if (!Platform.isAndroid) return;
    if (jobs.any((j) => j.isQueued || j.isRunning)) return;
    if (Get.isRegistered<LocalImageService>() &&
        Get.find<LocalImageService>().isGenerating.value) {
      return;
    }
    try {
      if (await FlutterBackgroundService().isRunning()) {
        FlutterBackgroundService().invoke('stopService');
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    final pruned = BackgroundJob.prune(jobs.toList());
    if (pruned.length != jobs.length) jobs.assignAll(pruned);
    await Get.find<HiveService>().setSetting(
      AppConstants.keyBackgroundJobs,
      jobs.map((j) => j.toMap()).toList(),
    );
  }
}
