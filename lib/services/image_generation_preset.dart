import '../core/constants.dart';
import '../ffi/sd_ffi_bindings.dart';

/// Recommended local image-generation settings for one model.
///
/// The old app-wide defaults (384x384, a 20-step CPU cap, CFG 7 for
/// every model, and no negative prompt) are a deformity recipe for
/// SD 1.5 people: the models were trained around a 512px short side,
/// photoreal checkpoints want 20-30 steps, and LCM/Lightning models
/// break at ordinary CFG. A preset is therefore resolved from the
/// catalog entry (or a conservative family heuristic for imports),
/// applied when the model loads, and only then may the user's own
/// edits in Settings replace it.
class ImageGenerationPreset {
  final int width;
  final int height;
  final int steps;
  final double cfgScale;
  final SampleMethod sampleMethod;
  final Schedule schedule;
  final String negativePrompt;

  const ImageGenerationPreset({
    required this.width,
    required this.height,
    required this.steps,
    required this.cfgScale,
    required this.sampleMethod,
    required this.schedule,
    this.negativePrompt = AppConstants.defaultImageNegativePrompt,
  });

  String get sizeLabel => '${width}x$height';

  ImageGenerationPreset copyWith({
    int? width,
    int? height,
    int? steps,
    double? cfgScale,
    SampleMethod? sampleMethod,
    Schedule? schedule,
    String? negativePrompt,
  }) {
    return ImageGenerationPreset(
      width: width ?? this.width,
      height: height ?? this.height,
      steps: steps ?? this.steps,
      cfgScale: cfgScale ?? this.cfgScale,
      sampleMethod: sampleMethod ?? this.sampleMethod,
      schedule: schedule ?? this.schedule,
      negativePrompt: negativePrompt ?? this.negativePrompt,
    );
  }

  /// Values safe to hand to sd.cpp, whatever was saved or edited.
  ImageGenerationPreset get normalized {
    int dimension(int value) {
      final clamped = value.clamp(256, 1024).toInt();
      return (clamped ~/ 8) * 8;
    }

    return copyWith(
      width: dimension(width),
      height: dimension(height),
      steps: steps.clamp(1, AppConstants.maxImageSteps).toInt(),
      cfgScale: cfgScale.clamp(1.0, 12.0).toDouble(),
    );
  }

  /// The memory guard always wins over a preset or a user edit.
  /// SDXL generation is scaled down (aspect preserved) so neither
  /// side exceeds 384px; steps/CFG/negative are left alone.
  ImageGenerationPreset guarded({required bool isSdxl}) {
    final base = normalized;
    if (!isSdxl) return base;
    final longest = base.width > base.height ? base.width : base.height;
    if (longest <= 384) return base;
    final scale = 384 / longest;
    int scaled(int value) => (((value * scale) ~/ 8) * 8).clamp(256, 384);
    return base.copyWith(
      width: scaled(base.width),
      height: scaled(base.height),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ImageGenerationPreset &&
      other.width == width &&
      other.height == height &&
      other.steps == steps &&
      other.cfgScale == cfgScale &&
      other.sampleMethod == sampleMethod &&
      other.schedule == schedule &&
      other.negativePrompt == negativePrompt;

  @override
  int get hashCode => Object.hash(
        width,
        height,
        steps,
        cfgScale,
        sampleMethod,
        schedule,
        negativePrompt,
      );
}

SampleMethod parseImageSampleMethod(String? value) {
  return switch (value?.toLowerCase()) {
    'euler' => SampleMethod.euler,
    'dpmpp2m' || 'dpm++2m' || 'dpmpp_2m' => SampleMethod.dpmpp2m,
    'lcm' => SampleMethod.lcm,
    'euler_a' || 'eulera' => SampleMethod.eulerA,
    _ => SampleMethod.dpmpp2m,
  };
}

String imageSampleMethodKey(SampleMethod method) {
  return switch (method) {
    SampleMethod.euler => 'euler',
    SampleMethod.dpmpp2m => 'dpmpp2m',
    SampleMethod.lcm => 'lcm',
    _ => 'euler_a',
  };
}

Schedule parseImageSchedule(String? value) {
  return switch (value?.toLowerCase()) {
    'karras' => Schedule.karras,
    'lcm' => Schedule.lcm,
    'discrete' => Schedule.discrete,
    _ => Schedule.karras,
  };
}

String imageScheduleKey(Schedule schedule) {
  return switch (schedule) {
    Schedule.karras => 'karras',
    Schedule.lcm => 'lcm',
    _ => 'discrete',
  };
}

ImageGenerationPreset _heuristicPreset(String identity) {
  final lower = identity.toLowerCase();
  final compact = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final distilled = compact.contains('lcm') ||
      compact.contains('distilled') ||
      compact.contains('turbo') ||
      compact.contains('lightning') ||
      compact.contains('sdxs');

  if (AppConstants.isSdxlImageModel(identity)) {
    return ImageGenerationPreset(
      width: 384,
      height: 384,
      steps: distilled ? 6 : 28,
      cfgScale: distilled ? 1.5 : 7,
      sampleMethod: distilled ? SampleMethod.euler : SampleMethod.dpmpp2m,
      schedule: distilled ? Schedule.discrete : Schedule.karras,
    );
  }
  if (distilled) {
    return const ImageGenerationPreset(
      width: 512,
      height: 768,
      steps: 8,
      cfgScale: 1.5,
      sampleMethod: SampleMethod.lcm,
      schedule: Schedule.lcm,
    );
  }
  if (compact.contains('cyberrealistic')) {
    return const ImageGenerationPreset(
      width: 512,
      height: 768,
      steps: 28,
      cfgScale: 7.5,
      sampleMethod: SampleMethod.dpmpp2m,
      schedule: Schedule.karras,
    );
  }
  if (compact.contains('epicrealism')) {
    return const ImageGenerationPreset(
      width: 512,
      height: 768,
      steps: 20,
      cfgScale: 5,
      sampleMethod: SampleMethod.dpmpp2m,
      schedule: Schedule.karras,
    );
  }
  if (compact.contains('majicmix')) {
    return const ImageGenerationPreset(
      width: 512,
      height: 768,
      steps: 20,
      cfgScale: 6,
      sampleMethod: SampleMethod.dpmpp2m,
      schedule: Schedule.karras,
    );
  }
  if (compact.contains('anylora')) {
    return const ImageGenerationPreset(
      width: 512,
      height: 768,
      steps: 25,
      cfgScale: 7,
      sampleMethod: SampleMethod.eulerA,
      schedule: Schedule.discrete,
    );
  }
  // Unknown/imported SD 1.5: its native portrait shape, enough steps
  // for anatomy, ordinary CFG, and the deformity negative below.
  return const ImageGenerationPreset(
    width: 512,
    height: 768,
    steps: 25,
    cfgScale: 7,
    sampleMethod: SampleMethod.dpmpp2m,
    schedule: Schedule.karras,
  );
}

/// The recommended preset for a catalog filename/name or an imported
/// model's filename/path. Catalog `gen_*` values win over heuristics.
ImageGenerationPreset imageGenerationPresetForModel(String identity) {
  final base = identity.split('/').last.toLowerCase();
  Map<String, String>? entry;
  for (final model in AppConstants.availableModels) {
    if (model['template'] != 'sd') continue;
    if (model['filename']?.toLowerCase() == base ||
        model['name']?.toLowerCase() == identity.toLowerCase()) {
      entry = model;
      break;
    }
  }
  final fallback = _heuristicPreset(
    entry == null ? identity : '${entry['name']} ${entry['filename']}',
  );
  if (entry == null) return fallback.normalized;

  int intValue(String key, int fallbackValue) =>
      int.tryParse(entry![key] ?? '') ?? fallbackValue;
  double doubleValue(String key, double fallbackValue) =>
      double.tryParse(entry![key] ?? '') ?? fallbackValue;

  return ImageGenerationPreset(
    width: intValue('gen_width', fallback.width),
    height: intValue('gen_height', fallback.height),
    steps: intValue('gen_steps', fallback.steps),
    cfgScale: doubleValue('gen_cfg', fallback.cfgScale),
    sampleMethod: entry.containsKey('gen_sampler')
        ? parseImageSampleMethod(entry['gen_sampler'])
        : fallback.sampleMethod,
    schedule: entry.containsKey('gen_schedule')
        ? parseImageSchedule(entry['gen_schedule'])
        : fallback.schedule,
    negativePrompt: entry['gen_negative'] ?? fallback.negativePrompt,
  ).normalized;
}

/// Which settings generation must use for the loaded model.
///
/// A preset is applied on load and recorded against that model's
/// identity. While the identity still matches, [saved] is the user's
/// post-load edit and wins. A mismatch means another model was loaded
/// through a path that did not sync Settings, so its preset wins over
/// stale values from the previous model.
ImageGenerationPreset resolveImageGenerationSettings({
  required String loadedModelName,
  required String? presetModelName,
  required ImageGenerationPreset saved,
}) {
  final resolved = presetModelName == loadedModelName
      ? saved
      : imageGenerationPresetForModel(loadedModelName);
  return resolved.guarded(
    isSdxl: AppConstants.isSdxlImageModel(loadedModelName),
  );
}
