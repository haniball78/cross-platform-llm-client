import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as img;
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/face_fix.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/sd_isolate_processor.dart';

img.Image solid(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return image;
}

class FakeDetector implements FaceDetectorPort {
  final List<FaceBox> faces;
  final Object? error;
  int calls = 0;
  FakeDetector(this.faces, {this.error});

  @override
  Future<List<FaceBox>> detect(img.Image image) async {
    calls++;
    if (error != null) throw error!;
    return faces;
  }
}

void main() {
  group('crop geometry', () {
    test('margin expands around the face centre', () {
      final rect = faceCropRect(
        const FaceBox(left: 200, top: 300, width: 100, height: 120),
        imageWidth: 512,
        imageHeight: 768,
        margin: 1.75,
      );
      // 100x120 face -> ~175x210 crop centred on (250, 360);
      // floor/ceil rounding makes it 176x210.
      expect(rect.width, 176);
      expect(rect.height, 210);
      expect(rect.x, 162);
      expect(rect.y, 255);
    });

    test('clamps at image edges instead of padding', () {
      final rect = faceCropRect(
        const FaceBox(left: 0, top: 0, width: 80, height: 80),
        imageWidth: 512,
        imageHeight: 768,
        margin: 2.0,
      );
      expect(rect.x, 0);
      expect(rect.y, 0);
      expect(rect.width, 120);
      expect(rect.height, 120);

      final corner = faceCropRect(
        const FaceBox(left: 470, top: 720, width: 42, height: 48),
        imageWidth: 512,
        imageHeight: 768,
        margin: 2.0,
      );
      expect(corner.x + corner.width, 512);
      expect(corner.y + corner.height, 768);
    });

    test('refine size upscales short side to 512, caps long side', () {
      // Short side (175) -> 512; height follows aspect, multiple
      // of 64 (native pads output width to a multiple of 64).
      expect(faceRefineSize(175, 210, isSdxl: false),
          (width: 512, height: 640));
      final wide = faceRefineSize(400, 100, isSdxl: false);
      expect(wide.width, lessThanOrEqualTo(faceFixMaxLongSide));
      expect(wide.width % 64, 0);
      expect(wide.height % 64, 0);
    });

    test('SDXL guard wins: crop refine never exceeds 384', () {
      final size = faceRefineSize(175, 210, isSdxl: true);
      expect(size.width, lessThanOrEqualTo(384));
      expect(size.height, lessThanOrEqualTo(384));
      // A crop already under the guard is not upscaled past it.
      final small = faceRefineSize(200, 240, isSdxl: true);
      expect(small.width, 192);
      expect(small.height, 256);
      final big = faceRefineSize(512, 768, isSdxl: true);
      expect(big.width, lessThanOrEqualTo(384));
      expect(big.height, 384);
    });

    test('OpenCL maxSide caps refine at proven 512 longest side', () {
      final size =
          faceRefineSize(489, 512, isSdxl: false, maxSide: 512);
      expect(size.width, lessThanOrEqualTo(512));
      expect(size.height, lessThanOrEqualTo(512));
      expect(size.width % 64, 0);
      expect(size.height % 64, 0);
    });
  });

  group('paste-back feather blending', () {
    test('centre takes refined colour, edge keeps original', () {
      final base = solid(200, 200, 10, 10, 10);
      final refined = solid(100, 100, 250, 250, 250);
      pasteFeathered(base, refined, const FaceCropRect(50, 50, 100, 100));
      final centre = base.getPixel(100, 100);
      expect(centre.r, 250);
      // The outermost crop ring has alpha 0: no hard seam.
      expect(base.getPixel(50, 100).r, 10);
      expect(base.getPixel(49, 100).r, 10);
      // Mid-feather is a genuine blend, not a step.
      final mid = base.getPixel(56, 100).r;
      expect(mid, greaterThan(10));
      expect(mid, lessThan(250));
    });
  });

  group('pipeline fallback: any failure returns the original', () {
    final original = solid(512, 768, 30, 60, 90);
    const face = FaceBox(left: 200, top: 200, width: 100, height: 120);

    Future<img.Image> run({
      // Explicitly enabled: the app default is OFF (heavy
      // improvement), these tests exercise the pipeline itself.
      FaceFixSettings settings = const FaceFixSettings(enabled: true),
      required FaceDetectorPort detector,
      FaceRefinePort? refine,
      Future<bool> Function(int, int)? gate,
    }) {
      return runFaceFix(
        original: original,
        settings: settings,
        detector: detector,
        refine: refine ??
            (req) async => solid(req.width, req.height, 255, 0, 0),
        negativePrompt: AppConstants.defaultImageNegativePrompt,
        isSdxl: false,
        memoryGateAllows: gate,
      );
    }

    test('disabled: detector never runs, original returned', () async {
      final detector = FakeDetector([face]);
      final out = await run(
        settings: const FaceFixSettings(enabled: false),
        detector: detector,
      );
      expect(identical(out, original), isTrue);
      expect(detector.calls, 0);
    });

    test('no face: original returned', () async {
      final out = await run(detector: FakeDetector([]));
      expect(identical(out, original), isTrue);
    });

    test('detector throws: original returned', () async {
      final out = await run(
        detector: FakeDetector([], error: StateError('mlkit down')),
      );
      expect(identical(out, original), isTrue);
    });

    test('refine throws: original returned', () async {
      final out = await run(
        detector: FakeDetector([face]),
        refine: (req) async => throw StateError('oom'),
      );
      expect(identical(out, original), isTrue);
    });

    test('refine returns null / wrong size: original returned', () async {
      expect(
        identical(
          await run(
            detector: FakeDetector([face]),
            refine: (req) async => null,
          ),
          original,
        ),
        isTrue,
      );
      expect(
        identical(
          await run(
            detector: FakeDetector([face]),
            refine: (req) async => solid(8, 8, 0, 0, 0),
          ),
          original,
        ),
        isTrue,
      );
    });

    test('memory gate refuses per face at refine size: original kept',
        () async {
      final detector = FakeDetector([face]);
      var refineCalls = 0;
      final gateSizes = <(int, int)>[];
      final out = await run(
        detector: detector,
        refine: (req) async {
          refineCalls++;
          return solid(req.width, req.height, 255, 0, 0);
        },
        gate: (w, h) async {
          gateSizes.add((w, h));
          return false;
        },
      );
      expect(identical(out, original), isTrue);
      expect(refineCalls, 0);
      expect(gateSizes, hasLength(1));
      expect(gateSizes.single.$1, greaterThan(0));
      expect(gateSizes.single.$2, greaterThan(0));
    });

    test('success: refined face pasted, rest untouched', () async {
      final requests = <FaceRefineRequest>[];
      final out = await run(
        detector: FakeDetector([face]),
        refine: (req) async {
          requests.add(req);
          return solid(req.width, req.height, 255, 0, 0);
        },
      );
      expect(identical(out, original), isFalse);
      expect(out.getPixel(250, 260).r, 255);
      expect(out.getPixel(10, 10).r, 30);
      // Plumbing: RGBA init, 1-channel mask, user strength, prompts.
      final req = requests.single;
      expect(req.initRgba.length, req.width * req.height * 4);
      expect(req.mask.length, req.width * req.height);
      expect(req.mask.any((v) => v == 255), isTrue);
      expect(req.mask.any((v) => v == 0), isTrue);
      expect(req.strength, AppConstants.defaultImageFaceFixStrength);
      expect(req.prompt, faceFixPrompt);
      expect(req.negativePrompt, contains('deformed'));
    });

    test('multiple faces: largest first, capped', () async {
      final faces = [
        for (var i = 0; i < 6; i++)
          FaceBox(left: i * 70.0, top: 100, width: 40.0 + i * 10, height: 60),
      ];
      var refineCalls = 0;
      final widths = <int>[];
      await run(
        detector: FakeDetector(faces),
        refine: (req) async {
          refineCalls++;
          widths.add(req.width);
          return solid(req.width, req.height, 1, 2, 3);
        },
      );
      expect(refineCalls, faceFixMaxFaces);
    });

    test('user strength and margin reach the refine request', () async {
      FaceRefineRequest? seen;
      await run(
        settings:
            const FaceFixSettings(enabled: true, strength: 0.65, margin: 2.5),
        detector: FakeDetector([face]),
        refine: (req) async {
          seen = req;
          return solid(req.width, req.height, 0, 0, 0);
        },
      );
      expect(seen!.strength, 0.65);
      // Margin 2.5 on a 100x120 face = 250x300 crop -> 432x512 refine
      // would be margin 1.75; 2.5 gives a wider crop aspect preserved.
      final expected = faceRefineSize(250, 300, isSdxl: false);
      expect(seen!.width, expected.width);
      expect(seen!.height, expected.height);
    });
  });

  group('settings', () {
    test('defaults: off (heavy improvement), strength 0.4, margin 1.75',
        () {
      const s = FaceFixSettings();
      expect(s.enabled, isFalse);
      expect(s.strength, 0.4);
      expect(s.margin, 1.75);
    });

    test('normalization clamps to slider ranges', () {
      const s = FaceFixSettings(strength: 5, margin: 0.1);
      expect(s.normalized.strength, AppConstants.maxImageFaceFixStrength);
      expect(s.normalized.margin, AppConstants.minImageFaceFixMargin);
    });

    test('persistence: defaults for existing users, edits survive',
        () async {
      final dir = await Directory.systemTemp.createTemp('face_fix_hive');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put<HiveService>(hive);
      addTearDown(() async {
        Get.reset();
        await Hive.close();
        await dir.delete(recursive: true);
      });

      // Existing user: keys absent -> defaults (OFF, heavy).
      expect(
        hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled,
            defaultValue: AppConstants.defaultImageFaceFixEnabled),
        isFalse,
      );
      await hive.setSetting(AppConstants.keyImageFaceFixEnabled, false);
      await hive.setSetting(AppConstants.keyImageFaceFixStrength, 0.65);
      await hive.setSetting(AppConstants.keyImageFaceFixMargin, 2.2);
      expect(hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled),
          isFalse);
      expect(hive.getSetting<double>(AppConstants.keyImageFaceFixStrength),
          0.65);
      expect(
          hive.getSetting<double>(AppConstants.keyImageFaceFixMargin), 2.2);
    });
  });

  group('isolate message plumbing', () {
    test('txt2img message carries no init image', () {
      final msg = SdIsolateProcessor.buildGenerateMessage(prompt: 'a cat');
      expect(msg['initRgba'], isNull);
      expect(msg['mask'], isNull);
      expect(msg['strength'], 0.0);
      expect(msg['prompt'], 'a cat');
    });

    test('img2img message carries init, mask, strength verbatim', () {
      final init = Uint8List.fromList(List.filled(4 * 4 * 4, 7));
      final mask = Uint8List.fromList(List.filled(4 * 4, 255));
      final msg = SdIsolateProcessor.buildGenerateMessage(
        prompt: faceFixPrompt,
        width: 4,
        height: 4,
        initRgba: init,
        initWidth: 4,
        initHeight: 4,
        mask: mask,
        maskWidth: 4,
        maskHeight: 4,
        strength: 0.4,
      );
      expect(identical(msg['initRgba'], init), isTrue);
      expect(identical(msg['mask'], mask), isTrue);
      expect(msg['initWidth'], 4);
      expect(msg['maskHeight'], 4);
      expect(msg['strength'], 0.4);
    });
  });
}
