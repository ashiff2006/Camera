import 'package:cloud_firestore/cloud_firestore.dart';

/// A camera device registered in Firestore at `devices/{id}`.
class DeviceModel {
  static const String defaultName = 'Camere';
  static const String statusUnpaired = 'unpaired';
  static const String statusPaired = 'paired';

  const DeviceModel({
    required this.id,
    this.name = defaultName,
    this.ownerId,
    this.status = statusUnpaired,
    this.isOnline = false,
    this.lastHeartbeat,
    required this.createdAt,
  });

  final String id;
  final String? name;
  final String? ownerId;
  final String status;
  final bool isOnline;
  final DateTime? lastHeartbeat;
  final DateTime createdAt;

  bool get isPaired => status == statusPaired && ownerId != null;

  factory DeviceModel.fromFirestore(DocumentSnapshot doc) {
    final data = (doc.data() as Map<String, dynamic>?) ?? const {};
    return DeviceModel(
      id: doc.id,
      name: data['name'] as String? ?? defaultName,
      ownerId: data['ownerId'] as String?,
      status: data['status'] as String? ?? statusUnpaired,
      isOnline: data['isOnline'] as bool? ?? false,
      lastHeartbeat: _toDateTime(data['lastHeartbeat']),
      createdAt: _toDateTime(data['createdAt']) ?? DateTime.now(),
    );
  }

  static DateTime? _toDateTime(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }
}
