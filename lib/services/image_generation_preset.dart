import 'dart:convert';
import 'dart:typed_data';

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
  ///
  /// Dimensions are multiples of 64, not just 8: the native pipeline
  /// pads its output width up to a multiple of 64 (device-proven
  /// 2026-12-13: a requested 336x512 came back 384x512 and the
  /// exact-size check threw the finished image away). Requesting a
  /// multiple of 64 makes requested == returned by construction on
  /// every backend; [cropPaddedRgb] is the defensive second line.
  ImageGenerationPreset get normalized {
    int dimension(int value) {
      final clamped = value.clamp(256, 1024).toInt();
      return (clamped ~/ 64) * 64;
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
  ///
  /// OpenCL SD 1.5 is capped at the device-proven 512px longest side:
  /// 512x512 generated fine on the S24 Ultra, while the 512x768
  /// portrait preset died allocating a 1152 MiB ggml OpenCL compute
  /// buffer (2026-12-13). Aspect is preserved, so the portrait
  /// preset runs 320x512 on OpenCL and keeps 512x768 on CPU (and on
  /// the automatic CPU retry after an allocation failure). Until a
  /// larger OpenCL size is proven on device, this cap stays.
  ImageGenerationPreset guarded({
    required bool isSdxl,
    Backend backend = Backend.cpu,
  }) {
    final base = normalized;
    if (isSdxl) {
      final longest = base.width > base.height ? base.width : base.height;
      if (longest <= 384) return base;
      final scale = 384 / longest;
      int scaled(int value) =>
          (((value * scale) ~/ 64) * 64).clamp(256, 384).toInt();
      return base.copyWith(
        width: scaled(base.width),
        height: scaled(base.height),
      );
    }
    if (backend == Backend.opencl) {
      final longest = base.width > base.height ? base.width : base.height;
      if (longest <= 512) return base;
      final scale = 512 / longest;
      int scaled(int value) =>
          (((value * scale) ~/ 64) * 64).clamp(256, 512).toInt();
      return base.copyWith(
        width: scaled(base.width),
        height: scaled(base.height),
      );
    }
    return base;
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
      // Non-distilled SDXL runs CPU-only at 384px on a phone; 28
      // steps was unusably slow on device (2026-12-13). 20 is the
      // honest default — the user can raise it in Settings.
      steps: distilled ? 6 : 20,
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

/// Switchable image-quality improvements (2026-12-13).
///
/// The fixes added 2026-12-12 made generation heavier on the phone,
/// so each improvement is a persisted toggle: ON applies it, OFF
/// returns the original light behaviour. Light improvements cost
/// no generation time and default ON; heavy ones default OFF (the
/// user's explicit choice). Toggles only shape the DEFAULT for a
/// model — a manual edit saved per model always wins over both
/// preset and toggles. Safety fixes (memory gate, native GGUF
/// weights, padded-result accept, cancel) have no toggle: they
/// cost nothing and OFF would reintroduce crashes.
class ImageImprovementToggles {
  /// Light: deformity negative prompt in the default settings.
  final bool negativePrompt;

  /// Light: preset CFG/sampler/schedule (not size, not steps).
  final bool presetQuality;

  /// Heavy: face-fix refine pass (extra generation per face, and
  /// the encode-capable full-VAE load it needs).
  final bool faceFix;

  /// Heavy: large preset dimensions (512x768 portrait class).
  /// OFF scales the default down to the original 384px class.
  final bool largeDimensions;

  /// Heavy: preset step count (e.g. 28). OFF caps the default at
  /// the original light step count.
  final bool moreSteps;

  const ImageImprovementToggles({
    this.negativePrompt = AppConstants.defaultImageImproveNegativePrompt,
    this.presetQuality = AppConstants.defaultImageImprovePresetQuality,
    this.faceFix = AppConstants.defaultImageFaceFixEnabled,
    this.largeDimensions = AppConstants.defaultImageImproveLargeDimensions,
    this.moreSteps = AppConstants.defaultImageImproveMoreSteps,
  });

  /// Every improvement on (the full 2026-12-12 behaviour).
  static const allOn = ImageImprovementToggles(
    negativePrompt: true,
    presetQuality: true,
    faceFix: true,
    largeDimensions: true,
    moreSteps: true,
  );

  bool get anyHeavyOn => faceFix || largeDimensions || moreSteps;

  /// Original light mode: every heavy improvement off at once.
  /// Light toggles keep the user's choice.
  ImageImprovementToggles get originalLight => copyWith(
        faceFix: false,
        largeDimensions: false,
        moreSteps: false,
      );

  ImageImprovementToggles copyWith({
    bool? negativePrompt,
    bool? presetQuality,
    bool? faceFix,
    bool? largeDimensions,
    bool? moreSteps,
  }) {
    return ImageImprovementToggles(
      negativePrompt: negativePrompt ?? this.negativePrompt,
      presetQuality: presetQuality ?? this.presetQuality,
      faceFix: faceFix ?? this.faceFix,
      largeDimensions: largeDimensions ?? this.largeDimensions,
      moreSteps: moreSteps ?? this.moreSteps,
    );
  }

  /// Stored values -> toggles. Before the migration marker exists
  /// the defaults apply whatever was stored before: an existing
  /// user whose face fix was ON gets heavy OFF until they turn it
  /// back on themselves (2026-12-13 user decision).
  factory ImageImprovementToggles.fromStored({
    required bool migrated,
    bool? negativePrompt,
    bool? presetQuality,
    bool? faceFix,
    bool? largeDimensions,
    bool? moreSteps,
  }) {
    if (!migrated) return const ImageImprovementToggles();
    return ImageImprovementToggles(
      negativePrompt:
          negativePrompt ?? AppConstants.defaultImageImproveNegativePrompt,
      presetQuality:
          presetQuality ?? AppConstants.defaultImageImprovePresetQuality,
      faceFix: faceFix ?? AppConstants.defaultImageFaceFixEnabled,
      largeDimensions:
          largeDimensions ?? AppConstants.defaultImageImproveLargeDimensions,
      moreSteps: moreSteps ?? AppConstants.defaultImageImproveMoreSteps,
    );
  }

  /// Key/value writes the one-time migration must persist, or empty
  /// when it already ran. Writes the defaults explicitly (face fix
  /// OFF even if previously ON) so later reads are unambiguous.
  /// Face-fix strength/margin are not touched.
  static Map<String, Object> migrationWrites({required bool migrated}) {
    if (migrated) return const {};
    const defaults = ImageImprovementToggles();
    return {
      AppConstants.keyImageImproveNegativePrompt: defaults.negativePrompt,
      AppConstants.keyImageImprovePresetQuality: defaults.presetQuality,
      AppConstants.keyImageFaceFixEnabled: defaults.faceFix,
      AppConstants.keyImageImproveLargeDimensions: defaults.largeDimensions,
      AppConstants.keyImageImproveMoreSteps: defaults.moreSteps,
      AppConstants.keyImageImprovementsMigrated: true,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ImageImprovementToggles &&
      other.negativePrompt == negativePrompt &&
      other.presetQuality == presetQuality &&
      other.faceFix == faceFix &&
      other.largeDimensions == largeDimensions &&
      other.moreSteps == moreSteps;

  @override
  int get hashCode => Object.hash(
        negativePrompt,
        presetQuality,
        faceFix,
        largeDimensions,
        moreSteps,
      );
}

/// Shape a model's preset into the default settings under [toggles].
///
/// OFF values are the original light behaviour: no negative prompt,
/// plain CFG/sampler/schedule, 384px-class size (aspect preserved),
/// light step count (never raising a distilled model's low preset).
ImageGenerationPreset applyImageImprovementToggles(
  ImageGenerationPreset preset,
  ImageImprovementToggles toggles,
) {
  var result = preset;
  if (!toggles.negativePrompt) {
    result = result.copyWith(negativePrompt: '');
  }
  if (!toggles.presetQuality) {
    // Exact pre-2026-12-12 generation defaults: CFG 7, Euler A,
    // discrete schedule (the old generate() defaults).
    result = result.copyWith(
      cfgScale: AppConstants.defaultImageGenCfg,
      sampleMethod: SampleMethod.eulerA,
      schedule: Schedule.discrete,
    );
  }
  if (!toggles.largeDimensions) {
    // Exact original size: square 384x384 auto, whatever the
    // preset's portrait dimensions were.
    final longest = result.width > result.height
        ? result.width
        : result.height;
    if (longest > AppConstants.lightImageMaxSide) {
      result = result.copyWith(
        width: AppConstants.lightImageMaxSide,
        height: AppConstants.lightImageMaxSide,
      );
    }
  }
  if (!toggles.moreSteps && result.steps > AppConstants.lightImageSteps) {
    result = result.copyWith(steps: AppConstants.lightImageSteps);
  }
  return result.normalized;
}

/// Whether [saved] is just a preset-applied default (full preset or
/// toggle-shaped) rather than a manual user edit. The pre-per-model
/// migration adopts differing saved values as user edits; without
/// this check, yesterday's heavy preset values would be adopted as
/// an "edit" and defeat heavy-OFF defaults.
bool isPresetAppliedImageSettings({
  required ImageGenerationPreset saved,
  required String modelName,
  required ImageImprovementToggles toggles,
}) {
  final preset = imageGenerationPresetForModel(modelName);
  return saved == preset ||
      saved == applyImageImprovementToggles(preset, toggles) ||
      saved ==
          applyImageImprovementToggles(
              preset, ImageImprovementToggles.allOn);
}

/// Which settings generation must use for the loaded model — the
/// single resolution every display (chat chip/stepper, Settings)
/// and generation itself must share.
///
/// The user's per-model saved adjustments ([userSettings]) win
/// first, always: device-proven 2026-12-13, Pony ran 24 user steps
/// while the chat chip still showed the preset's 12, because the
/// display resolved through stale saved keys instead of the
/// per-model record. Without a user record, [saved] wins while the
/// preset identity matches; a mismatch means another model was
/// loaded through a path that did not sync Settings, so its
/// toggle-shaped preset wins over stale values.
ImageGenerationPreset resolveImageGenerationSettings({
  required String loadedModelName,
  required String? presetModelName,
  required ImageGenerationPreset saved,
  Backend backend = Backend.cpu,
  ImageImprovementToggles toggles = const ImageImprovementToggles(),
  Map<String, ImageGenerationPreset> userSettings = const {},
}) {
  final resolved = userSettings[loadedModelName] ??
      (presetModelName == loadedModelName
          ? saved
          : applyImageImprovementToggles(
              imageGenerationPresetForModel(loadedModelName), toggles));
  return resolved.guarded(
    isSdxl: AppConstants.isSdxlImageModel(loadedModelName),
    backend: backend,
  );
}

/// Whether a failed generation should be retried once on CPU.
///
/// Only a GPU compute-buffer allocation failure qualifies: that is
/// the device-proven OpenCL failure (1152 MiB buffer at 512x768,
/// 2026-12-13), and the same request fits in system RAM on CPU.
/// Other failures (cancel, bad prompt, missing img2img) must not
/// silently reload the model and burn minutes retrying.
bool shouldFallbackToCpuAfterGenerationFailure({
  required Backend backend,
  required String? error,
}) {
  if (backend == Backend.cpu || backend == Backend.metal) return false;
  final text = (error ?? '').toLowerCase();
  if (text.contains('cancel')) return false;
  final allocation = text.contains('alloc') &&
      (text.contains('fail') || text.contains('buffer'));
  final computeBuffer = text.contains('compute buffer');
  final outOfMemory = text.contains('out of memory') ||
      text.contains('out-of-memory') ||
      text.contains('oom');
  return allocation || computeBuffer || outOfMemory;
}

/// Per-model user-adjusted generation settings, persisted as one
/// JSON map (model filename -> settings) under
/// [AppConstants.keyImageGenUserSettings].
///
/// A manual edit ALWAYS wins for that model, across reload and app
/// restart. The preset is only the initial default for a model the
/// user has never adjusted. Before this, every load reapplied the
/// preset over the saved values, so a user who set 28 steps on Pony
/// (preset 12) silently got 12 back on the next load (2026-12-13).
Map<String, Object?> imagePresetToJson(ImageGenerationPreset preset) => {
      'width': preset.width,
      'height': preset.height,
      'steps': preset.steps,
      'cfg': preset.cfgScale,
      'sampler': imageSampleMethodKey(preset.sampleMethod),
      'schedule': imageScheduleKey(preset.schedule),
      'negative': preset.negativePrompt,
    };

ImageGenerationPreset? imagePresetFromJson(Object? value) {
  if (value is! Map) return null;
  int intOf(String key, int fallback) =>
      value[key] is num ? (value[key] as num).toInt() : fallback;
  return ImageGenerationPreset(
    width: intOf('width', AppConstants.defaultImageGenWidth),
    height: intOf('height', AppConstants.defaultImageGenHeight),
    steps: intOf('steps', AppConstants.defaultImageSteps),
    cfgScale: value['cfg'] is num
        ? (value['cfg'] as num).toDouble()
        : AppConstants.defaultImageGenCfg,
    sampleMethod: parseImageSampleMethod(value['sampler'] as String?),
    schedule: parseImageSchedule(value['schedule'] as String?),
    negativePrompt: value['negative'] as String? ??
        AppConstants.defaultImageNegativePrompt,
  ).normalized;
}

Map<String, ImageGenerationPreset> decodeImageUserSettings(String? json) {
  if (json == null || json.isEmpty) return {};
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        if (imagePresetFromJson(entry.value) != null)
          entry.key.toString(): imagePresetFromJson(entry.value)!,
    };
  } catch (_) {
    return {};
  }
}

String encodeImageUserSettings(
  Map<String, ImageGenerationPreset> settings,
) =>
    jsonEncode({
      for (final entry in settings.entries)
        entry.key: imagePresetToJson(entry.value),
    });

/// Settings a load of [modelName] must apply: the user's own saved
/// adjustments for that model if they exist (they always win over
/// preset and toggles), else its toggle-shaped preset default.
ImageGenerationPreset resolveImageSettingsForLoad({
  required String modelName,
  required Map<String, ImageGenerationPreset> userSettings,
  ImageImprovementToggles toggles = const ImageImprovementToggles(),
}) =>
    userSettings[modelName] ??
    applyImageImprovementToggles(
        imageGenerationPresetForModel(modelName), toggles);

/// Whether a load may attempt the GPU backend the user selected,
/// and if not, the plain reason the UI must show instead of
/// silently staying on CPU.
///
/// SDXL no longer vetoes GPU by itself: with flash attention on
/// OpenCL, the 384px size cap, native quantized weights, load
/// candidates [GPU, CPU], and the generation-time CPU retry on
/// allocation failure, an explicit user GPU choice is attempted and
/// falls back honestly. The user's own GPU Safety size guard still
/// vetoes, but its reason is returned for display, never swallowed.
({bool useGpu, String? reason}) resolveImageBackendUse({
  required bool forceCpu,
  required int modelSizeMb,
  required int gpuGuardMb,
}) {
  if (forceCpu) return (useGpu: false, reason: null);
  if (gpuGuardMb > 0 && modelSizeMb >= gpuGuardMb) {
    return (
      useGpu: false,
      reason: 'This model is ${modelSizeMb}MB, at or above your '
          'GPU Safety size (${gpuGuardMb}MB), so it loaded on CPU. '
          'Raise GPU Safety in Settings to try GPU for it.',
    );
  }
  return (useGpu: true, reason: null);
}

/// Accept a native RGB result whose width (or height) was padded up
/// to a multiple of 64 and crop it back to the requested size.
///
/// Device-proven 2026-12-13: 336x512 requested, 384x512 returned
/// (589824 bytes), and the finished 401s generation was thrown away
/// by an exact-size check. Dimensions are now multiples of 64 by
/// construction ([ImageGenerationPreset.normalized]), so this is
/// the defensive line for any path that still sends another size
/// (face-fix refine, older saved settings). Returns null only when
/// the buffer cannot be a padded version of the requested image.
Uint8List? cropPaddedRgb(
  Uint8List bytes, {
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0) return null;
  if (bytes.length == width * height * 3) return bytes;
  // Width padded (the observed native behaviour): rows are wider.
  if (bytes.length % (height * 3) == 0) {
    final paddedWidth = bytes.length ~/ (height * 3);
    if (paddedWidth > width && paddedWidth % 64 == 0) {
      final out = Uint8List(width * height * 3);
      for (var y = 0; y < height; y++) {
        out.setRange(
          y * width * 3,
          (y + 1) * width * 3,
          bytes,
          y * paddedWidth * 3,
        );
      }
      return out;
    }
  }
  // Height padded: extra rows at the end, crop is a prefix.
  if (bytes.length % (width * 3) == 0) {
    final paddedHeight = bytes.length ~/ (width * 3);
    if (paddedHeight > height && paddedHeight % 64 == 0) {
      return Uint8List.sublistView(bytes, 0, width * height * 3);
    }
  }
  return null;
}
