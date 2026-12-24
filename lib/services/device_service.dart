import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/device_model.dart';

/// Camera-side device registration and status. Never assigns an owner:
/// ownership is only set by the token redemption in pairing_service.dart,
/// which the Firestore rules verify.
class DeviceService {
  DeviceService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  static const String _deviceIdKey = 'deviceId';

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _devices =>
      _firestore.collection('devices');

  /// This installation's persistent device ID, created on first use.
  Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;

    final id = const Uuid().v4();
    await prefs.setString(_deviceIdKey, id);
    return id;
  }

  Future<void> _forgetDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_deviceIdKey);
  }

  /// Forgets this installation's device ID (used on logout).
  Future<void> forgetDevice() => _forgetDeviceId();

  /// Ensures `devices/{deviceId}` exists, bound to this camera's auth UID.
  /// If the stored device record belongs to a different sign-in (for
  /// example after the anonymous account was reset), a new ID is created.
  Future<DeviceModel> initializeCameraDevice() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) throw StateError('Camera must be signed in.');

    for (var attempt = 0; attempt < 2; attempt++) {
      final deviceId = await getOrCreateDeviceId();
      final ref = _devices.doc(deviceId);
      try {
        final snapshot = await ref.get();
        if (!snapshot.exists) {
          await ref.set({
            'status': DeviceModel.statusUnpaired,
            'isOnline': false,
            'createdAt': FieldValue.serverTimestamp(),
            'cameraUid': uid,
          });
        }
        return DeviceModel.fromFirestore(await ref.get());
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied' && attempt == 0) {
          await _forgetDeviceId();
          continue;
        }
        rethrow;
      }
    }
    throw StateError('Could not register this camera.');
  }

  Stream<DeviceModel?> streamDevice(String deviceId) {
    return _devices
        .doc(deviceId)
        .snapshots()
        .map((snap) => snap.exists ? DeviceModel.fromFirestore(snap) : null);
  }

  /// Owner-controlled human detection flag on `devices/{deviceId}`.
  Stream<bool> streamDetectionEnabled(String deviceId) {
    return _devices
        .doc(deviceId)
        .snapshots()
        .map((snap) => (snap.data()?['detectionEnabled'] as bool?) ?? false);
  }

  Future<void> sendHeartbeat(String deviceId) {
    return _devices.doc(deviceId).update({
      'isOnline': true,
      'lastHeartbeat': FieldValue.serverTimestamp(),
    });
  }

  Future<void> markOffline(String deviceId) {
    return _devices.doc(deviceId).update({
      'isOnline': false,
      'lastHeartbeat': FieldValue.serverTimestamp(),
    });
  }
}
