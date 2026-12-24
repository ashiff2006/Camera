import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

class PairingException implements Exception {
  const PairingException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Camera side of QR pairing. Must stay consistent with the Owner app and
/// firestore.rules (collection `pairing_tokens`, 120 second lifetime).
class PairingService {
  PairingService({FirebaseFirestore? firestore, FirebaseAuth? auth})
      : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  static const String qrPrefix = 'aura-pair:v1:';
  static const String _collection = 'pairing_tokens';
  static const Duration tokenLifetime = Duration(seconds: 120);
  static const String _invalidMessage =
      'This pairing code is invalid or has expired.';

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  /// Returns the token inside a scanned QR value, or null if it isn't ours.
  static String? extractToken(String? raw) {
    if (raw == null || !raw.startsWith(qrPrefix)) return null;
    final token = raw.substring(qrPrefix.length).trim();
    return token.isEmpty ? null : token;
  }

  /// Validates the token, then atomically marks it used and assigns the
  /// token's owner to this camera's device document. The owner UID comes from
  /// the token document, never from user input.
  Future<void> redeemToken({
    required String token,
    required String deviceId,
  }) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw const PairingException('The camera must be signed in.');
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{32,64}$').hasMatch(token)) {
      throw const PairingException(_invalidMessage);
    }

    try {
      final tokenRef = _firestore.collection(_collection).doc(token);
      final deviceRef = _firestore.collection('devices').doc(deviceId);

      final tokenSnap = await tokenRef
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      final tokenData = tokenSnap.data();
      if (!tokenSnap.exists || tokenData == null) {
        throw const PairingException(_invalidMessage);
      }

      // Friendly pre-checks. The Firestore rules enforce the same things
      // against the server clock.
      final createdAt = (tokenData['createdAt'] as Timestamp?)?.toDate();
      if (createdAt == null ||
          tokenData['usedAt'] != null ||
          DateTime.now().difference(createdAt) > tokenLifetime) {
        throw const PairingException(_invalidMessage);
      }

      final ownerId = tokenData['ownerId'];
      if (ownerId is! String || ownerId.isEmpty || ownerId == user.uid) {
        throw const PairingException(_invalidMessage);
      }

      final deviceSnap = await deviceRef
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      final deviceData = deviceSnap.data();
      if (!deviceSnap.exists || deviceData == null) {
        throw const PairingException(
          'This camera is not registered yet. Restart the app and retry.',
        );
      }
      if (deviceData['cameraUid'] != user.uid) {
        throw const PairingException(
          'This camera record belongs to a different sign-in. '
          'Restart the app and retry.',
        );
      }
      if (deviceData['ownerId'] != null) {
        throw const PairingException(
          'This camera is already paired. Unpair it from the owner app first.',
        );
      }

      final batch = _firestore.batch();
      batch.update(tokenRef, {
        'usedAt': FieldValue.serverTimestamp(),
        'usedBy': user.uid,
        'usedForDevice': deviceId,
      });
      batch.update(deviceRef, {
        'ownerId': ownerId,
        'status': 'paired',
        'pairedAt': FieldValue.serverTimestamp(),
        'pairedWithToken': token,
      });
      await batch.commit().timeout(const Duration(seconds: 10));
    } on PairingException {
      rethrow;
    } on FirebaseException catch (e) {
      throw PairingException(
        e.code == 'permission-denied'
            ? 'Pairing was rejected. The code may be expired or already used.'
            : 'Pairing failed. Please try again.',
      );
    } catch (_) {
      throw const PairingException('Pairing failed. Check your connection.');
    }
  }
}
