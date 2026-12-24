import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'package:object_detection/object_detection.dart' as od;

import 'package:image/image.dart' as img;

import 'animal_rules.dart';
import 'detection_box.dart';

/// Analyzes frames captured directly from the existing WebRTC video track.
///
/// A person counts as present when ML Kit finds a confident body pose, or,
/// when the pose model finds nothing (for example an upper-body close-up),
/// when it finds a face. captureFrame() returns an image with no orientation
/// metadata, so every frame is rotated upright (and downscaled) first. The
/// rotation is chosen by a heuristic, auto-probed until something is found,
/// then locked.
class PersonDetectionService {
  PersonDetectionService({this.onPersonDetected, this.onAnimalDetected});

  final Future<void> Function()? onPersonDetected;
  final Future<void> Function(String label, double score, String? photo)?
  onAnimalDetected;
  void Function(Uint8List)? onFrame;
  bool detectPeople = true;
  bool detectAnimals = false;
  final _animalGate = AnimalAlertGate();
  List<DetectionBox> _humanBoxes = const [];
  List<DetectionBox> _animalBoxes = const [];
  int _animalMisses = 0;

  /// Human-readable stats for an on-screen debug line.
  final ValueNotifier<String> debugStatus = ValueNotifier('waiting for frames');

  /// Person boxes (normalized 0..1) drawn over the camera preview.
  final ValueNotifier<List<DetectionBox>> boxes = ValueNotifier(const []);

  od.ObjectDetector? _detector;
  FaceDetector? _faceDetector;
  Timer? _timer;
  MediaStream? _stream;
  File? _frameFile;
  bool _processing = false;
  bool _disposed = false;
  int _generation =
      0; // bumped on start/stop so stale in-flight work is ignored
  DateTime? _lastAlertAt;
  bool _personWasVisible = false;
  String lastLabel = 'Person';
  double? _previousCenter; // normalized 0..1 across the frame width
 
  int _absentFrames = 0;
  int _hits = 0;

  // Last analyzed frame and the region to crop for the alert photo.
  Uint8List? _pendingFrame;
  ui.Rect? _pendingRect;

  /// JPEG (base64) of the person who triggered the latest alert, or null.
  String? lastPhotoBase64;

  // Orientation state (kept across stop/start; reset only by a new instance).
  List<int> _candidates = const []; // clockwise quarter turns to try, in order
  int _candidateIdx = 0;
  int _turns = 0;
  bool _rotationLocked = false;
  int _missStreak = 0;
  int _acceptedWhileProbing = 0;

  int _framesCaptured = 0;
  int _inferences = 0;
  final int _framesWithPose = 0;
  int _framesWithFace = 0;
  int _errors = 0;
  int _timeouts = 0;

  static const _alertCooldown = Duration(seconds: 4);

  // A person box must pass all of these (fractions of the frame) to count.
  // This is what filters out a lone hand or leg.
  static const _minPersonScore = 0.65;
  static const _minAnimalScore = 0.5;
  static const _sameObject = 0.6; // overlap at which two boxes are one thing
  static const _minBoxW = 0.07;
  static const _minBoxH = 0.15;
  static const _minBoxArea = 0.025;
  static const _detectOptions = od.ObjectDetectorOptions(
    scoreThreshold: 0.4,
    categoryAllowlist: [
      'person',
      'cat',
      'dog',
      'cow',
      'horse',
      'sheep',
      'bird',
      'bear',
      'elephant',
    ],
  );

  static const _movedFraction = 0.1; // center shift (fraction of width)
  static const _absentFramesToReset = 3; // misses before "person left"
  static const _maxSide = 640.0; // longest side sent to ML Kit
  static const _captureTimeout = Duration(seconds: 3);
  static const _prepareTimeout = Duration(seconds: 3);
  static const _inferTimeout = Duration(seconds: 5);
  static const _probeAfterMisses = 1; // misses before trying next rotation
  static const _lockAfterAccepted = 2; // accepted frames needed to lock

  bool get isRunning => _timer?.isActive ?? false;

  /// Applies the owner's switches without restarting the model, and removes
  /// whatever belongs to a type that was just turned off.
  void setModes({required bool people, required bool animals}) {
    detectPeople = people;
    detectAnimals = animals;
    if (!people) {
      _humanBoxes = const [];
      _hits = 0;
      _personWasVisible = false;
      _previousCenter = null;
    }
    if (!animals) {
      _animalBoxes = const [];
      _animalGate.reset();
    }
    _publishBoxes();
  }

  void _publishBoxes() {
    if (_disposed) return;
    // Only notify on a real change, so held boxes don't look like new frames
    // to the WebRTC sender.
    final next = [..._humanBoxes, ..._animalBoxes];
    if (!listEquals(next, boxes.value)) boxes.value = next;
  }

  void _log(String m) => debugPrint('[detection] $m');

  Future<void> start(MediaStream stream) async {
    if (_disposed || isRunning) return;
    _generation++;
    _processing = false; // a stale in-flight pass must not block the new run
    _missStreak = 0;
    _stream = stream;
    _frameFile = File(
      '${Directory.systemTemp.path}/aura_detect_frame_$_generation.png',
    );
    final startGen = _generation;
    final objectDetector = od.ObjectDetector();
    await objectDetector.initialize(
      model: od.ObjectDetectionModel.efficientDetLite0,
    );
    if (_disposed || startGen != _generation) {
      await objectDetector.dispose();
      return;
    }
    _detector = objectDetector;
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        performanceMode: FaceDetectorMode.fast,
        minFaceSize: 0.1,
      ),
    );
    _log(
      'started; gen=$_generation video tracks='
      '${stream.getVideoTracks().length}',
    );
    _timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      unawaited(_captureAndAnalyze());
    });
  }

  Uint8List? _lastThumb;
  DateTime? _lastMotionAt;

  Future<void> _trackMotion(Uint8List raw) async {
    final codec = await ui.instantiateImageCodec(raw, targetWidth: 64);
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData();
    image.dispose();
    codec.dispose();
    if (data == null) return;
    final pixels = Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    final before = _lastThumb;
    _lastThumb = pixels;
    if (before == null || before.length != pixels.length) return;
    var changed = 0;
    for (var i = 1; i < pixels.length; i += 4) {
      if ((pixels[i] - before[i]).abs() > 25) changed++;
    }
    if (changed > pixels.length / 4 * 0.01) _lastMotionAt = DateTime.now();
  }

  Future<void> _captureAndAnalyze() async {
    final detector = _detector;
    if (_disposed || _processing || detector == null) return;
    final tracks = _stream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) {
      _log('no video track on stream');
      return;
    }
    final track = tracks.first;
    if (!track.enabled) {
      _log('video track disabled');
      return;
    }

    final gen = _generation;
    _processing = true;
    final sw = Stopwatch()..start();
    try {
      // Timeout: a stalled capture must never pin _processing to true.
      final buffer = await track.captureFrame().timeout(_captureTimeout);
      _log('t capture ${sw.elapsedMilliseconds}ms');
      if (gen != _generation) return;
      final raw = buffer.asUint8List();
      _framesCaptured++;
      if (raw.isEmpty) {
        _log('frame #$_framesCaptured empty');
        return;
      }
      onFrame?.call(raw);

      await _trackMotion(raw);
      final prepared = await normalize(raw).timeout(_prepareTimeout);
      if (gen != _generation) return;
      final file = _frameFile;
      if (file == null) return;
      await file.writeAsBytes(prepared.bytes, flush: true);

      final input = InputImage.fromFilePath(file.path);

      // 1) Look for people and animals.
      final found = await detector
          .detect(prepared.bytes, options: _detectOptions)
          .timeout(_inferTimeout);
      if (gen != _generation) return;
      _inferences++;
      _log('t total through detect ${sw.elapsedMilliseconds}ms');

      String? label;
      var bestScore = 0.0;
      for (final o in found) {
        if (o.categoryName.toLowerCase() != 'person') continue;
        if (o.score >= 0.45 && o.score > bestScore) {
          bestScore = o.score;
          label = o.categoryName;
        }
      }
      final personBoxes = <DetectionBox>[];
      for (final o in found) {
        if (o.categoryName.toLowerCase() != 'person') continue;
        final b = o.boundingBox;
        personBoxes.add(
          DetectionBox(
            rect: ui.Rect.fromLTWH(
              b.topLeft.x / prepared.width,
              b.topLeft.y / prepared.height,
              b.width / prepared.width,
              b.height / prepared.height,
            ),
            label: 'Person ${(o.score * 100).round()}%',
            score: o.score,
          ),
        );
      }
      // Keep only a box that looks like a real person (not a lone hand/leg).
      DetectionBox? photoBox;
      for (final b in personBoxes) {
        final r = b.rect;
        final looksLikePerson =
            b.score >= _minPersonScore &&
            r.width >= _minBoxW &&
            r.height >= _minBoxH &&
            r.width * r.height >= _minBoxArea;
        if (looksLikePerson && (photoBox == null || b.score > photoBox.score)) {
          photoBox = b;
        }
      }
      if (photoBox == null || !detectPeople) label = null;
      ui.Rect? photoRect = photoBox == null
          ? null
          : _expand(photoBox.rect, 0.08);
      double? center = label == null ? null : photoBox!.rect.center.dx;
      var source = label ?? 'none';
      var faceCount = 0;
      DetectionBox? faceBox;

      // 2) No usable pose: fall back to face detection (upper-body shots).
      if (center == null) {
        final faceDetector = _faceDetector;
        if (faceDetector != null && detectPeople) {
          final allFaces = await faceDetector
              .processImage(input)
              .timeout(_inferTimeout);
          final animals = found.where(
            (o) => o.categoryName.toLowerCase() != 'person',
          );
          final faces = allFaces.where((f) {
            final c = f.boundingBox.center;
            final onAnimal = animals.any((a) {
              final b = a.boundingBox;
              return c.dx >= b.topLeft.x &&
                  c.dx <= b.topLeft.x + b.width &&
                  c.dy >= b.topLeft.y &&
                  c.dy <= b.topLeft.y + b.height;
            });
            return !onAnimal && (f.headEulerAngleZ ?? 0).abs() < 45;
          }).toList();
          if (gen != _generation) return;
          faceCount = faces.length;
          if (faces.isNotEmpty) {
            final largest = faces.reduce(
              (a, b) =>
                  a.boundingBox.width * a.boundingBox.height >=
                      b.boundingBox.width * b.boundingBox.height
                  ? a
                  : b,
            );
            center = largest.boundingBox.center.dx / prepared.width;
            source = 'face';
            _framesWithFace++;
            final fb = largest.boundingBox;
            photoRect = _expand(
              ui.Rect.fromLTWH(
                fb.left / prepared.width,
                fb.top / prepared.height,
                fb.width / prepared.width,
                fb.height / prepared.height,
              ),
              0.6,
            );
            faceBox = DetectionBox(
              rect: ui.Rect.fromLTWH(
                fb.left / prepared.width,
                fb.top / prepared.height,
                fb.width / prepared.width,
                fb.height / prepared.height,
              ),
              label: 'Face',
              score: 1,
            );
          }
        }
      }

      // 3) Animals, handled independently of people.
      final animalBoxes = <DetectionBox>[];
      if (detectAnimals) {
        for (final o in found) {
          final type = o.categoryName.toLowerCase();
          if (!animalTypes.contains(type) || o.score < _minAnimalScore) {
            continue;
          }
          final b = o.boundingBox;
          final rect = ui.Rect.fromLTWH(
            b.topLeft.x / prepared.width,
            b.topLeft.y / prepared.height,
            b.width / prepared.width,
            b.height / prepared.height,
          );
          // The same object also scored (higher) as a person: it is a human.
          final isHuman = personBoxes.any(
            (p) =>
                p.score >= o.score &&
                overlap(_area(p.rect), _area(rect)) > _sameObject,
          );
          if (isHuman) continue;
          animalBoxes.add(
            DetectionBox(
              rect: rect,
              label: '${capitalize(type)} ${(o.score * 100).round()}%',
              score: o.score,
              animal: type,
            ),
          );
        }
      }

      _log(
        'frame #$_framesCaptured (${raw.length}B -> '
        '${prepared.width}x${prepared.height}, turns=$_turns'
        '${_rotationLocked ? " locked" : ""}) found=[${found.map((o) => "${o.categoryName}:${o.score.toStringAsFixed(2)}").join(",")}]'
        'faces=$faceCount -> ${center == null ? "nobody" : source}',
      );

      // Did the model see anything we care about, moving or not? Only a
      // completely empty result should make us try another rotation.
      final sawSomething = center != null || animalBoxes.isNotEmpty;

      _pendingFrame = prepared.bytes;
      _pendingRect =
          photoRect ??
          (animalBoxes.isEmpty ? null : animalBoxes.first.rect);
      final moving = _lastMotionAt != null &&
          DateTime.now().difference(_lastMotionAt!).inSeconds < 3;

      // People: still objects don't raise alarms (unchanged behaviour).
      if (!moving || !detectPeople) {
        center = null;
        _humanBoxes = const [];
      } else if (faceBox != null) {
        _humanBoxes = [faceBox];
      } else if (personBoxes.isNotEmpty) {
        _humanBoxes = personBoxes;
      }

      // Animals: no motion requirement. Tolerate a few missed frames.
      if (!detectAnimals) {
        _animalBoxes = const [];
      } else if (animalBoxes.isNotEmpty) {
        _animalBoxes = animalBoxes;
        _animalMisses = 0;
      } else if (++_animalMisses >= _absentFramesToReset) {
        _animalBoxes = const [];
      }
      _publishBoxes();

      if (detectAnimals) await _alertAnimals(animalBoxes);
      if (gen != _generation) return;

      if (center == null) {
        _hits = 0;
      } else if (++_hits < 2) {
        return; // wait for the next frame to confirm
      }
      final accepted = await onPresence(center, source);
      if (accepted) {
        if (source == 'face') updateRotation(true);
      } else if (!sawSomething) {
        updateRotation(false);
      }
    } on TimeoutException catch (e) {
      _timeouts++;
      _log('TIMEOUT: $e');
    } catch (error, st) {
      _errors++;
      _log('ERROR: $error\n$st');
    } finally {
      if (gen == _generation) _processing = false;
      if (!_disposed) {
        debugStatus.value =
            'frames=$_framesCaptured infer=$_inferences '
            'pose=$_framesWithPose face=$_framesWithFace errors=$_errors '
            'timeouts=$_timeouts rot=${_turns * 90}'
            '${_rotationLocked ? "*" : "?"}';
      }
    }
  }

  /// Decodes the captured frame, downscales it, and rotates it clockwise by
  /// [_turns] quarter turns so the person is upright for ML Kit.
  Future<({Uint8List bytes, int width, int height})> normalize(
    Uint8List raw,
  ) async {
    final codec = await ui.instantiateImageCodec(raw);
    ui.Image? src;
    ui.Image? out;
    ui.Picture? picture;
    try {
      final frame = await codec.getNextFrame();
      src = frame.image;
      final w = src.width;
      final h = src.height;
      if (_candidates.isEmpty) initCandidates(w, h);

      final scale = math.min(1.0, _maxSide / math.max(w, h));
      final sw = w * scale;
      final sh = h * scale;
      final turns = _turns;
      final swap = turns.isOdd;
      final outW = (swap ? sh : sw).round();
      final outH = (swap ? sw : sh).round();

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      switch (turns) {
        case 1: // 90 degrees clockwise
          canvas.translate(sh, 0);
          canvas.rotate(math.pi / 2);
          break;
        case 2: // 180 degrees
          canvas.translate(sw, sh);
          canvas.rotate(math.pi);
          break;
        case 3: // 270 degrees clockwise
          canvas.translate(0, sw);
          canvas.rotate(-math.pi / 2);
          break;
      }
      canvas.scale(scale);
      canvas.drawImage(
        src,
        ui.Offset.zero,
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
      picture = recorder.endRecording();
      out = await picture.toImage(outW, outH);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('PNG encode returned null');
      return (
        bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        width: outW,
        height: outH,
      );
    } finally {
      src?.dispose();
      out?.dispose();
      picture?.dispose();
      codec.dispose();
    }
  }

  /// Picks the first rotation to try: a landscape frame on a portrait screen
  /// (or the reverse) needs a quarter turn; otherwise start unrotated.
  void initCandidates(int w, int h) {
    final views = ui.PlatformDispatcher.instance.views;
    final screenLandscape =
        views.isNotEmpty &&
        views.first.physicalSize.width > views.first.physicalSize.height;
    final frameLandscape = w > h;
    final first = frameLandscape != screenLandscape ? 1 : 0;
    _candidates = first == 1 ? const [1, 3, 0] : const [0, 1, 3];
    _candidateIdx = 0;
    _turns = _candidates.first;
    _log(
      'first frame ${w}x$h; screenLandscape=$screenLandscape; '
      'rotation order=$_candidates',
    );
  }

  /// Until a rotation finds a person (pose or face), cycle through the
  /// candidates. Once a few frames succeed, lock the rotation in.
  void updateRotation(bool accepted) {
    if (_rotationLocked) return;
    if (accepted) {
      _missStreak = 0;
      if (++_acceptedWhileProbing >= _lockAfterAccepted) {
        _rotationLocked = true;
        _log('rotation LOCKED at ${_turns * 90} degrees');
      }
      return;
    }
    if (++_missStreak >= _probeAfterMisses) {
      _missStreak = 0;
      _acceptedWhileProbing = 0;
      _candidateIdx = (_candidateIdx + 1) % _candidates.length;
      _turns = _candidates[_candidateIdx];
      _log('nobody found; probing rotation ${_turns * 90} degrees');
    }
  }

  static math.Rectangle<double> _area(ui.Rect r) =>
      math.Rectangle(r.left, r.top, r.width, r.height);

  /// Sends one alert per animal type that has newly appeared.
  Future<void> _alertAnimals(List<DetectionBox> seen) async {
    final due = _animalGate.update({
      for (final b in seen) b.animal!,
    }, DateTime.now());
    if (due.isEmpty) return;
    final photo = await _buildPhoto();
    for (final type in due) {
      if (!detectAnimals) return; // switched off while we were working
      final score = seen
          .where((b) => b.animal == type)
          .map((b) => b.score)
          .reduce(math.max);
      try {
        await onAnimalDetected?.call(capitalize(type), score, photo);
      } catch (e) {
        _log('onAnimalDetected failed: $e');
      }
    }
  }

  /// Applies appear/move/cooldown logic. [center] is null when nobody was
  /// found in this frame. Returns true when somebody was found.
  Future<bool> onPresence(double? center, String source) async {
    if (center == null) {
      // Tolerate a few missed frames before deciding the person has left, so
      // detection flicker doesn't create repeat "appeared" events.
      if (++_absentFrames >= _absentFramesToReset) {
        _humanBoxes = const [];
        _publishBoxes();
        _personWasVisible = false;
        _previousCenter = null;
      }
      return false;
    }
    _absentFrames = 0;

    final moved =
        _previousCenter != null &&
        (center - _previousCenter!).abs() >= _movedFraction;
    final appeared = !_personWasVisible;

    _personWasVisible = true;

    final now = DateTime.now();
    final cooledDown =
        _lastAlertAt == null || now.difference(_lastAlertAt!) >= _alertCooldown;
    _log(
      'person visible via $source: appeared=$appeared moved=$moved '
      'cooledDown=$cooledDown',
    );

    if (cooledDown) {
      _lastAlertAt = now;
      _previousCenter = center;
      lastLabel = 'Person';
      _log('EVENT FIRED');
      try {
        lastPhotoBase64 = await _buildPhoto();
        await onPersonDetected?.call();
      } catch (e) {
        _log('onPersonDetected failed: $e');
      }
    }
    return true;
  }

  /// Grows a normalized rect by [pad] (fraction of its size) on every side.
  static ui.Rect _expand(ui.Rect r, double pad) {
    double c(double v) => v.clamp(0.0, 1.0).toDouble();
    return ui.Rect.fromLTRB(
      c(r.left - r.width * pad),
      c(r.top - r.height * pad),
      c(r.right + r.width * pad),
      c(r.bottom + r.height * pad),
    );
  }

  /// Crops the person from the last analyzed frame and returns a small JPEG
  /// as base64, or null when there is nothing worth attaching.
  Future<String?> _buildPhoto() async {
    final frame = _pendingFrame;
    final rect = _pendingRect;
    if (frame == null || rect == null) return null;
    try {
      final jpg = await compute(_cropToJpeg, <String, Object>{
        'png': frame,
        'l': 0.0,
        't': 0.0,
        'r': 1.0,
        'b': 1.0,
        'boxes': <List<double>>[
          for (final d in boxes.value)
            [d.rect.left, d.rect.top, d.rect.right, d.rect.bottom],
        ],
      });
      return jpg == null ? null : base64Encode(jpg);
    } catch (e) {
      _log('photo failed: $e');
      return null;
    }
  }

  static Uint8List? _cropToJpeg(Map<String, Object> a) {
    final src = img.decodePng(a['png'] as Uint8List);
    if (src == null) return null;
    final l = a['l'] as double, t = a['t'] as double;
    final r = a['r'] as double, b = a['b'] as double;
    final x = (l * src.width).round().clamp(0, src.width - 1);
    final y = (t * src.height).round().clamp(0, src.height - 1);
    final w = math.min(((r - l) * src.width).round(), src.width - x);
    final h = math.min(((b - t) * src.height).round(), src.height - y);
    if (w < 24 || h < 24) return null;
    var out = img.copyCrop(src, x: x, y: y, width: w, height: h);
    const maxSide = 640;
    if (out.width > maxSide || out.height > maxSide) {
      out = out.width >= out.height
          ? img.copyResize(out, width: maxSide)
          : img.copyResize(out, height: maxSide);
    }
    int px(double v, int size) => (v * size).round().clamp(0, size - 1);
    for (final box in a['boxes'] as List<List<double>>) {
      img.drawRect(
        out,
        x1: px(box[0], out.width),
        y1: px(box[1], out.height),
        x2: px(box[2], out.width),
        y2: px(box[3], out.height),
        color: img.ColorRgb8(255, 0, 0),
        thickness: 4,
      );
    }
    return Uint8List.fromList(img.encodeJpg(out, quality: 70));
  }

  Future<void> stop() async {
    _generation++; // invalidate any in-flight capture/inference
    _timer?.cancel();
    _timer = null;
    final detector = _detector;
    final faceDetector = _faceDetector;
    _detector = null;
    _faceDetector = null;
    _stream = null; // do NOT stop tracks; WebRTC owns them
    _humanBoxes = const [];
    _animalBoxes = const [];
    _animalGate.reset();
    _animalMisses = 0;
    boxes.value = const [];
    try {
      await detector?.dispose();
    } catch (_) {}
    try {
      await faceDetector?.close();
    } catch (_) {}
    final file = _frameFile;
    _frameFile = null;
    try {
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    debugStatus.dispose();
    boxes.dispose();
  }
}
