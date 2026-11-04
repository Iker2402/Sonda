import 'dart:math';

/// A device this one synced with once by its code: from then on the two
/// prove who they are with [key] and sync by themselves on the same Wi-Fi.
class SyncPair {
  const SyncPair({required this.id, required this.name, required this.key});

  /// The other device's id ([SyncStore.syncDeviceId] over there).
  final String id;
  final String name;

  /// Secret shared by the two devices, made when they paired.
  final String key;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'key': key};

  factory SyncPair.fromJson(Map<String, dynamic> j) => SyncPair(
    id: j['id'] as String,
    name: j['name'] as String? ?? 'Dispositivo',
    key: j['key'] as String,
  );
}

/// Where a device keeps its sync id and the devices it paired with
/// (the app's settings; a plain object in the tests).
abstract class SyncStore {
  String get syncDeviceId;
  List<SyncPair> get syncPairs;
  set syncPairs(List<SyncPair> v);

  /// Sync by itself with the paired devices on the same Wi-Fi.
  bool get autoSync;
}

/// A random id or key of [bytes] bytes, as hex.
String randomHex(int bytes) {
  final r = Random.secure();
  return [
    for (var i = 0; i < bytes; i++)
      r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}
