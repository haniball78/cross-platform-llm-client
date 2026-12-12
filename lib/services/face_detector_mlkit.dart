import 'dart:io';
import 'dart:typed_data';

import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'face_fix.dart';

/// ML Kit face detection adapter.
///
/// google_mlkit_face_detection 0.15.1 bundles the model statically
/// (com.google.mlkit:face-detection:16.1.7 in its android/build.gradle),
/// so detection works fully offline with no Play Services download —
/// the right behaviour for this app. minSdk 21 / compileSdk 36 /
/// Flutter >=3.44 all fit this repo (minSdk 28, compileSdk 36,
/// CI Flutter 3.44.9). Cost: ~6.9 MB APK growth for the bundled
/// model (Google's documented figure).
///
/// The image crosses as a temporary PNG file: InputImage.fromFilePath
/// is the unambiguous still-image path, unlike fromBytes where the
/// bgra8888 byte order has historically been a footgun.
class MlKitFaceDetector implements FaceDetectorPort {
  @override
  Future<List<FaceBox>> detect(img.Image image) async {
    final detector = FaceDetector(
      options: FaceDetectorOptions(
        // Still image, not a camera stream: accurate mode is worth
        // its small cost. minFaceSize is a fraction of image width;
        // 0.05 catches faces down to ~26px in a 512px-wide portrait.
        performanceMode: FaceDetectorMode.accurate,
        minFaceSize: 0.05,
      ),
    );
    File? temp;
    try {
      final dir = await getTemporaryDirectory();
      temp = File(
        '${dir.path}/face_fix_detect_'
        '${DateTime.now().microsecondsSinceEpoch}.png',
      );
      await temp.writeAsBytes(
        Uint8List.fromList(img.encodePng(image)),
        flush: true,
      );
      final faces = await detector.processImage(
        InputImage.fromFilePath(temp.path),
      );
      return faces
          .map(
            (f) => FaceBox(
              left: f.boundingBox.left,
              top: f.boundingBox.top,
              width: f.boundingBox.width,
              height: f.boundingBox.height,
            ),
          )
          .toList();
    } finally {
      await detector.close();
      try {
        await temp?.delete();
      } catch (_) {
        // A leftover temp PNG is harmless; never fail detection on it.
      }
    }
  }
}
