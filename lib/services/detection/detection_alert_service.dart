import 'package:cloud_firestore/cloud_firestore.dart';

/// Firestore-backed alert history. Documents live under the paired device so
/// the existing ownerId/deviceId relationship remains intact.
class DetectionAlertService {
  DetectionAlertService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _alerts(String deviceId) =>
      _firestore.collection('devices').doc(deviceId).collection('alerts');

  Future<void> recordPersonDetected({
    required String deviceId,
    required String ownerId,
    double? confidence,
    String label = 'Person',
    String? photoBase64,
  }) async {
    await _alerts(deviceId).add({
      'type': 'person_detected',
      'title': '$label detected',
      'message': '$label detected by your camera.',
      'deviceId': deviceId,
      'ownerId': ownerId,
      'confidence': ?confidence,
      'photoBase64': ?photoBase64,
      'createdAt': FieldValue.serverTimestamp(),
      'read': false,
    });
  }

  Future<void> recordAnimalDetected({
    required String deviceId,
    required String ownerId,
    required String label,
    double? confidence,
    String? photoBase64,
  }) async {
    await _alerts(deviceId).add({
      'type': 'animal_detected',
      'title': '$label detected',
      'message': '$label detected by your camera.',
      'deviceId': deviceId,
      'ownerId': ownerId,
      'confidence': ?confidence,
      'photoBase64': ?photoBase64,
      'createdAt': FieldValue.serverTimestamp(),
      'read': false,
    });
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> streamOwnerAlerts(
    String ownerUid,
  ) {
    // Collection-group queries require a matching Firestore index and security
    // rules. This service uses a collection-group query so one owner can see
    // alerts from all paired devices.
    return _firestore
        .collectionGroup('alerts')
        .where('ownerId', isEqualTo: ownerUid)
        .orderBy('createdAt', descending: true)
        .limit(100)
        .snapshots()
        .map((snapshot) => snapshot.docs);
  }

  Future<void> markRead(String deviceId, String alertId) =>
      _alerts(deviceId).doc(alertId).update({'read': true});
}
