import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/detection/dark_detector.dart';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../models/device_model.dart';
import '../services/device_service.dart';
import '../services/pairing_service.dart';
import '../services/webrtc_service.dart';
import '../services/detection/detection_alert_service.dart';
import '../services/detection/person_detection_service.dart';
import 'qr_scanner_view.dart';
import 'camera_live_view.dart';

/// Opens straight into the QR scanner while unpaired. Once the backend
/// rules accept the pairing, the device stream fli
/// s to "paired".
class CameraHomeScreen extends StatefulWidget {
  const CameraHomeScreen({super.key});

  @override
  State<CameraHomeScreen> createState() => _CameraHomeScreenState();
}

class _CameraHomeScreenState extends State<CameraHomeScreen> {
  static const Duration _heartbeatInterval = Duration(seconds: 5);
  final _darkDetector = DarkDetector();
  Timer? _darkTimer;
  bool _darkBusy = false;
  DateTime _lastDarkCheck = DateTime(2000);

  final _deviceService = DeviceService();
  final _pairingService = PairingService();
  final _webrtcService = WebRTCService();
  final _renderer = RTCVideoRenderer();
  late final Future<void> _rendererInit = _renderer.initialize();
  MediaStream? _localStream;
  bool _streamBusy = false;
  String? _streamStatus;

  StreamSubscription<({bool people, bool animals})>? _detectionSub;
  bool _detectionEnabled = false;
  bool _humanOn = false;
  bool _animalOn = false;
  bool _flagsKnown = false;
  String? _currentOwnerId;
  bool _syncRunning = false;
  bool _syncQueued = false;
  late final PersonDetectionService _detector = PersonDetectionService(
    onPersonDetected: _onPersonDetected,
    onAnimalDetected: _onAnimalDetected,
  );

  String? _deviceId;
  Stream<DeviceModel?>? _stream;
  String? _error;
  bool _isPaired = false;
  Timer? _heartbeatTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_rendererInit);
    _init();
    _detector.onFrame = (frame) => unawaited(_checkDark(frame));
    _darkTimer = Timer.periodic(const Duration(seconds: 1), (_) => _darkTick());
  }

  /// Captures its own frame only while person detection is off.
  Future<void> _darkTick() async {
    if (_detector.isRunning) return;
    final tracks = _localStream?.getVideoTracks();
    if (tracks == null || tracks.isEmpty) return;
    try {
      final buffer = await tracks.first.captureFrame();
      await _checkDark(buffer.asUint8List());
    } catch (e) {
      debugPrint('[dark] capture failed: $e');
    }
  }

  Future<void> _checkDark(Uint8List frame) async {
    final id = _deviceId;
    if (id == null || !_isPaired || _darkBusy) return;
    final now = DateTime.now();
    if (now.difference(_lastDarkCheck).inMilliseconds < 700) return;
    _darkBusy = true;
    _lastDarkCheck = now;
    try {
      await _darkDetector.check(id, frame);
    } catch (e) {
      debugPrint('[dark] check failed: $e');
    } finally {
      _darkBusy = false;
    }
  }

  @override
  void dispose() {
    _darkTimer?.cancel();
    _heartbeatTimer?.cancel();
    final id = _deviceId;
    if (id != null && _isPaired) {
      unawaited(_deviceService.markOffline(id).catchError((_) {}));
    }
    unawaited(_stopStreaming());
    unawaited(_detector.dispose());
    _renderer.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _init() async {
    setState(() => _error = null);
    try {
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously();
      }
      final device = await _deviceService.initializeCameraDevice();
      if (!mounted) return;
      setState(() {
        _deviceId = device.id;
        _stream = _deviceService.streamDevice(device.id);
      });
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.code == 'operation-not-allowed'
            ? 'Anonymous sign-in is disabled. Enable it in Firebase Console '
                  '> Authentication > Sign-in method.'
            : 'Sign-in failed (${e.code}). Check your connection.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _error =
            'Could not set up this camera. '
            'Check your connection and try again.',
      );
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text(
          'This camera will go offline. Logging in again registers it as a '
          'new camera, so it must be paired again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    _heartbeatTimer?.cancel();
    final id = _deviceId;
    if (id != null && _isPaired) {
      try {
        await _deviceService
            .markOffline(id)
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        // Best effort.
      }
    }
    _isPaired = false; // stops dispose() from writing after sign-out
    await _stopStreaming();
    await _deviceService.forgetDevice();
    await FirebaseAuth.instance.signOut();
  }

  /// Starts the lens and answers the owner's live-feed request.
  Future<void> _startStreaming() async {
    final id = _deviceId;
    if (id == null || _streamBusy || _localStream != null) return;
    _streamBusy = true;
    try {
      if (!mounted) return;

      // Give the QR scanner a moment to release the lens.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await _rendererInit;

      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': {
          'facingMode': 'environment',
          'width': {'ideal': 960},
          'height': {'ideal': 540},
          'frameRate': {'ideal': 15},
        },
      });
      if (!mounted || !_isPaired) {
        for (final t in stream.getTracks()) {
          t.stop();
        }
        await stream.dispose();
        return;
      }

      _localStream = stream;
      _renderer.srcObject = stream;
      _webrtcService.detectionSource = _detector.boxes;
      await _webrtcService.answerCall(id, stream);
      _listenDetection(id);
      if (mounted) {
        setState(
          () => _streamStatus =
              'Live feed ready. Waiting for the owner to open it.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _streamStatus =
              'Could not start the camera. Allow camera and microphone '
              'access in the phone settings.',
        );
      }
    } finally {
      _streamBusy = false;
    }
  }

  void _listenDetection(String deviceId) {
    _detectionSub?.cancel();
    _detectionSub = FirebaseFirestore.instance
        .doc('devices/$deviceId')
        .snapshots()
        .map(
          (d) => (
            people: d.data()?['detectionEnabled'] == true,
            animals: d.data()?['animalDetectionEnabled'] == true,
          ),
        )
        .listen(
          (flags) {
            final (:people, :animals) = flags;
            _detector.detectAnimals = animals;
            _detector.setModes(people: people, animals: animals);
            if (!_flagsKnown || people != _humanOn || animals != _animalOn) {
              debugPrint('[detection] human=$people animal=$animals');
              _flagsKnown = true;
              _humanOn = people;
              _animalOn = animals;
              if (mounted) {
                setState(
                  () => _streamStatus =
                      'Human detection ${people ? 'ON' : 'OFF'}  |  '
                      'Animal detection ${animals ? 'ON' : 'OFF'}',
                );
              }
            }
            final enabled = people || animals;
            // Heartbeats also update this document: don't restart for those, or
            // while the model is still loading.
            if (enabled == _detectionEnabled &&
                (!enabled || _detector.isRunning || _syncRunning)) {
              return;
            }
            _detectionEnabled = enabled;
            unawaited(_syncDetection());
          },
          onError: (Object e) =>
              debugPrint('[detection] flag listener error: $e'),
        );
  }

  /// Starts or stops the detector to match the owner's switch. Calls never
  /// overlap; one re-run is queued if another arrives mid-sync.
  Future<void> _syncDetection() async {
    if (_syncRunning) {
      _syncQueued = true;
      return;
    }
    _syncRunning = true;
    try {
      do {
        _syncQueued = false;
        await _detector.stop();
        final stream = _localStream;
        final ownerId = _currentOwnerId;
        if (_detectionEnabled &&
            stream != null &&
            ownerId != null &&
            ownerId.isNotEmpty &&
            mounted) {
          try {
            await _detector.start(stream);
            debugPrint('[detection] started');
          } catch (e) {
            debugPrint('[detection] START FAILED: $e');
            if (mounted) {
              setState(() => _streamStatus = 'Detection failed to start: $e');
            }
          }
        }
      } while (_syncQueued && mounted);
    } finally {
      _syncRunning = false;
    }
  }

  String _labelWithScore() {
    final found = _detector.boxes.value;
    if (found.isEmpty || found.first.label == 'Face') {
      return _detector.lastLabel;
    }
    final best = found.map((b) => b.score).reduce((a, b) => a > b ? a : b);
    return '${_detector.lastLabel} (${(best * 100).round()}%)';
  }

  Future<void> _onPersonDetected() async {
    final id = _deviceId;
    final ownerId = _currentOwnerId;
    if (id == null || ownerId == null) {
      debugPrint('[detection] alert skipped: id=$id owner=$ownerId');
      return;
    }
    try {
      await DetectionAlertService().recordPersonDetected(
        deviceId: id,
        ownerId: ownerId,
        label: _labelWithScore(),
        photoBase64: _detector.lastPhotoBase64,
      );
      debugPrint('[detection] alert written');
    } catch (e) {
      debugPrint('[detection] alert write FAILED: $e');
    }
  }

  Future<void> _onAnimalDetected(
    String label,
    double score,
    String? photo,
  ) async {
    final id = _deviceId;
    final ownerId = _currentOwnerId;
    if (id == null || ownerId == null) return;
    try {
      await DetectionAlertService().recordAnimalDetected(
        deviceId: id,
        ownerId: ownerId,
        label: label,
        confidence: score,
        photoBase64: photo,
      );
      debugPrint('[detection] $label alert written');
    } catch (e) {
      debugPrint('[detection] animal alert write FAILED: $e');
    }
  }

  Future<void> _stopStreaming() async {
    final id = _deviceId;
    final stream = _localStream;
    _localStream = null;
    _streamStatus = null;
    await _detectionSub?.cancel();
    _detectionSub = null;
    _detectionEnabled = false;
    _humanOn = false;
    _animalOn = false;
    _flagsKnown = false;
    await _detector.stop();
    _renderer.srcObject = null;
    if (id != null) {
      try {
        await _webrtcService.endCall(id);
      } catch (_) {
        // Best effort. The signaling room may already be gone.
      }
    }
    if (stream != null) {
      for (final t in stream.getTracks()) {
        t.stop();
      }
      await stream.dispose();
    }
  }

  Future<void> _redeem(String token) async {
    final id = _deviceId;
    if (id == null) {
      throw const PairingException('Camera is not ready yet.');
    }
    await _pairingService.redeemToken(token: token, deviceId: id);
  }

  void _onPairedChanged(bool paired) {
    if (paired == _isPaired) return;
    _isPaired = paired;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      SystemChrome.setEnabledSystemUIMode(
        paired ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
      setState(() {});
    });
    _heartbeatTimer?.cancel();
    if (paired) {
      _beat();
      _heartbeatTimer = Timer.periodic(_heartbeatInterval, (_) => _beat());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isPaired) unawaited(_startStreaming());
      });
    } else {
      unawaited(_stopStreaming());
    }
  }

  void _beat() {
    final id = _deviceId;
    if (!mounted || id == null) return;
    _deviceService.sendHeartbeat(id).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _isPaired ? Colors.black : null,
      appBar: _isPaired
          ? null
          : AppBar(
              title: const Text('Camere'),
              leading: Padding(
                padding: const EdgeInsets.all(8),
                child: Image.asset('assets/camere_logo.png'),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.logout),
                  tooltip: 'Log out',
                  onPressed: _logout,
                ),
              ],
            ),
      body: _isPaired ? _buildBody() : SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _init, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }

    final stream = _stream;
    if (stream == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return StreamBuilder<DeviceModel?>(
      stream: stream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Could not load device status. Check your connection.',
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final device = snapshot.data!;
        _currentOwnerId = device.ownerId;
        _onPairedChanged(device.isPaired);

        if (device.isPaired) {
          return CameraLiveView(
            device: device,
            renderer: _renderer,
            hasStream: _localStream != null,
            boxes: _detector.boxes,
            humanOn: _humanOn,
            animalOn: _animalOn,
            status: _streamStatus,
            debugStatus: _detector.debugStatus,
            onLogout: _logout,
          );
        }
        return QrScannerView(onToken: _redeem);
      },
    );
  }
}
