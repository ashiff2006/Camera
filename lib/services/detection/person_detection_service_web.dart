import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'detection_box.dart';
/// Web builds keep the live camera and WebRTC feed working, but native
/// ML Kit frame analysis is Android-only.
class PersonDetectionService {
  PersonDetectionService({this.onPersonDetected, this.onAnimalDetected});

  final Future<void> Function()? onPersonDetected;
  final Future<void> Function(String label, double score, String? photo)?
  onAnimalDetected;
  void Function(Uint8List)? onFrame; // never called on web
  bool detectPeople = true;
  bool detectAnimals = false;
  final ValueNotifier<String> debugStatus =
      ValueNotifier('Human detection is not available on web');
  final ValueNotifier<List<DetectionBox>> boxes = ValueNotifier(const []);

  bool _running = false;
  String lastLabel = 'Person';
  String? lastPhotoBase64;

  bool get isRunning => _running;

  void setModes({required bool people, required bool animals}) {
    detectPeople = people;
    detectAnimals = animals;
  }

  Future<void> start(MediaStream stream) async {
    _running = false;
    debugStatus.value =
        'Human detection is unavailable on web. Live video remains available.';
  }

  Future<void> stop() async {
    _running = false;
  }

  Future<void> dispose() async {
    await stop();
    debugStatus.dispose();
  }
}
