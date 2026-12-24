import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';

class DarkDetector {
  int _darkFrames = 0;
  bool? _reported;

  Future<void> check(String deviceId, Uint8List imageBytes) async {
    final codec = await ui.instantiateImageCodec(imageBytes, targetWidth: 32);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    image.dispose();
    codec.dispose();

    var total = 0.0;
    for (var i = 0; i < data.lengthInBytes; i += 4) {
      total += 0.299 * data.getUint8(i) +
          0.587 * data.getUint8(i + 1) +
          0.114 * data.getUint8(i + 2);
    }
    final average = total / (data.lengthInBytes / 4);
    _darkFrames = average < 30 ? _darkFrames + 1 : 0;

    final dark = _darkFrames >= 2; // ignore a single bad frame
    if (dark == _reported) return;
    await FirebaseFirestore.instance
        .collection('devices')
        .doc(deviceId)
        .update({'isDark': dark});
    _reported = dark;
  }
}