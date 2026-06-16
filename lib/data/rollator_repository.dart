import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'rollator_policy.dart';
import 'rollator_mqtt_client.dart';

abstract class RollatorRepository {
  Future<RollatorRecord> createRollator({String? label});
  Future<RollatorClaimResult> claimCurrentUserToRollator(String rollatorCode);
  Future<void> unlinkCurrentUserFromRollator(String rollatorCode);
  Stream<RollatorRecord?> watchRollatorByCode(String rollatorCode);
  /// Stream boolean SOS — emit true saat tombol ditekan, false saat direset.
  Stream<bool> watchSos(String rollatorCode);
  /// Reset field sos menjadi false di Firestore.
  Future<void> clearSos(String rollatorCode);
  /// Stream sosHistory dari document rollator.
  Stream<List<SosHistoryEntry>> watchSosHistory(String rollatorCode);
  /// Stream status gas realtime — true = sedang ditekan/berjalan.
  Stream<bool> watchGas(String rollatorCode);
  /// Stream status IMU realtime — 'jalan', 'diam', atau 'offline'.
  Stream<ImuStatus> watchImuStatus(String rollatorCode);
  /// Stream data IMU lengkap dari dokumen rollator utama.
  Stream<ImuData> watchImuData(String rollatorCode);
  /// Stream riwayat gas dari sub-collection 'gas', terbaru di atas.
  Stream<List<GasHistoryEntry>> watchGasHistory(String rollatorCode);
  /// Stream riwayat IMU dari sub-collection 'imuHistory', terbaru di atas.
  Stream<List<ImuHistoryEntry>> watchImuHistory(String rollatorCode);
  /// Stream total menit berjalan hari ini, dihitung dari imuHistory.
  Stream<int> watchWalkingTimeMinutesToday(String rollatorCode);
}

class DemoRollatorRepository implements RollatorRepository {
  const DemoRollatorRepository();

  @override
  Future<RollatorRecord> createRollator({String? label}) async {
    final code = 'DEMO-${DateTime.now().millisecondsSinceEpoch}';
    return RollatorRecord(
      code: code,
      label: label,
      linkedAccountIds: const [],
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<RollatorClaimResult> claimCurrentUserToRollator(String rollatorCode) async {
    final code = rollatorCode.trim();
    if (code.isEmpty) {
      return const RollatorClaimResult.failure('Rollator code cannot be empty.');
    }
    return RollatorClaimResult.success(
      RollatorRecord(
        code: code,
        label: 'Demo Rollator',
        linkedAccountIds: const ['demo-user'],
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  @override
  Future<void> unlinkCurrentUserFromRollator(String rollatorCode) async {}

  @override
  Stream<RollatorRecord?> watchRollatorByCode(String rollatorCode) {
    return Stream<RollatorRecord?>.value(
      RollatorRecord(
        code: rollatorCode.trim(),
        label: 'Demo Rollator',
        linkedAccountIds: const ['demo-user'],
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  @override
  Stream<bool> watchSos(String rollatorCode) => Stream<bool>.value(false);

  @override
  Future<void> clearSos(String rollatorCode) async {}

  @override
  Stream<List<SosHistoryEntry>> watchSosHistory(String rollatorCode) =>
      Stream<List<SosHistoryEntry>>.value(const []);

  @override
  Stream<bool> watchGas(String rollatorCode) => Stream<bool>.value(false);

  @override
  Stream<List<GasHistoryEntry>> watchGasHistory(String rollatorCode) =>
      Stream<List<GasHistoryEntry>>.value(const []);

  @override
  Stream<ImuStatus> watchImuStatus(String rollatorCode) =>
      Stream<ImuStatus>.value(ImuStatus.diam);

  @override
  Stream<ImuData> watchImuData(String rollatorCode) =>
      Stream<ImuData>.value(ImuData.offline());

  @override
  Stream<List<ImuHistoryEntry>> watchImuHistory(String rollatorCode) =>
      Stream<List<ImuHistoryEntry>>.value(const []);

  @override
  Stream<int> watchWalkingTimeMinutesToday(String rollatorCode) =>
      Stream<int>.value(0);
}

class FirebaseRollatorRepository implements RollatorRepository {
  FirebaseRollatorRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this.collection = 'rollators',
    RollatorMqttClient? mqttClient,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance,
        _mqttClient = mqttClient;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final String collection;
  final RollatorMqttClient? _mqttClient;
  static String? _fallbackUid;

  CollectionReference<Map<String, dynamic>> get _rollators => _firestore.collection(collection);

  /// Pilih sumber realtime secara dinamis: pakai MQTT saat broker terkoneksi,
  /// jatuh ke Firestore saat belum/terputus — dan **berpindah otomatis** begitu
  /// status koneksi berubah.
  ///
  /// Ini memperbaiki bug "tidak realtime": sebelumnya pemilihan MQTT vs Firestore
  /// dilakukan sekali saat UI subscribe. Karena `connect()` berjalan async di
  /// background, saat StreamBuilder pertama subscribe MQTT biasanya belum
  /// connected, sehingga stream terkunci selamanya ke Firestore meski MQTT
  /// connect sepersekian detik kemudian. Dengan mendengarkan [connectionStream],
  /// stream akan langsung beralih ke MQTT begitu broker siap.
  Stream<T> _liveOrFirestore<T>({
    required Stream<T> Function() mqtt,
    required Stream<T> Function() firestore,
  }) {
    final client = _mqttClient;
    if (client == null) return firestore();

    late StreamController<T> controller;
    StreamSubscription<bool>? connSub;
    StreamSubscription<T>? sourceSub;
    bool? usingMqtt; // null = belum ada sumber terpasang

    void attach(bool mqttConnected) {
      // Hindari re-subscribe ke sumber yang sama.
      if (usingMqtt == mqttConnected) return;
      usingMqtt = mqttConnected;
      sourceSub?.cancel();
      final source = mqttConnected ? mqtt() : firestore();
      sourceSub = source.listen(
        controller.add,
        onError: controller.addError,
      );
    }

    controller = StreamController<T>.broadcast(
      onListen: () {
        attach(client.isConnected);
        connSub = client.connectionStream.listen(attach);
      },
      onCancel: () {
        connSub?.cancel();
        sourceSub?.cancel();
        connSub = null;
        sourceSub = null;
        usingMqtt = null;
      },
    );

    return controller.stream;
  }

  Future<String> _ensureAuthenticatedUid() async {
    final existingUser = _auth.currentUser;
    if (existingUser != null && existingUser.uid.trim().isNotEmpty) {
      return existingUser.uid.trim();
    }

    try {
      final credential = await _auth.signInAnonymously();
      final uid = credential.user?.uid.trim();
      if (uid == null || uid.isEmpty) {
        throw StateError('Unable to create a temporary session. Check Firebase Auth setup.');
      }
      return uid;
    } on FirebaseAuthException catch (error) {
      if (error.code == 'unknown' && (error.message ?? '').contains('CONFIGURATION_NOT_FOUND')) {
        _fallbackUid ??= 'fallback-${DateTime.now().millisecondsSinceEpoch}';
        return _fallbackUid!;
      }
      final msg = error.message ?? '';
      if (msg.contains('Failed to connect') || msg.contains('network') || msg.contains('SocketException')) {
        throw StateError('Koneksi internet gagal. Pastikan HP Anda sudah terputus dari WiFi perangkat (AP) dan terhubung kembali ke internet (WiFi rumah / paket data), lalu coba lagi.');
      }
      throw StateError('Firebase Auth error: ${error.code} - ${error.message}');
    } catch (e) {
      final errorStr = e.toString();
      if (errorStr.contains('Failed to connect') || errorStr.contains('SocketException') || errorStr.contains('network')) {
        throw StateError('Koneksi internet gagal. Pastikan HP Anda sudah terputus dari WiFi perangkat (AP) dan terhubung kembali ke internet (WiFi rumah / paket data), lalu coba lagi.');
      }
      _fallbackUid ??= 'fallback-${DateTime.now().millisecondsSinceEpoch}';
      return _fallbackUid!;
    }
  }

  @override
  Future<RollatorRecord> createRollator({String? label}) async {
    await _ensureAuthenticatedUid();
    final docRef = _rollators.doc();
    final cleanedLabel = label?.trim();
    final now = FieldValue.serverTimestamp();

    await docRef.set({
      'code': docRef.id,
      'label': cleanedLabel == null || cleanedLabel.isEmpty ? null : cleanedLabel,
      'linkedAccountIds': <String>[],
      'createdAt': now,
      'updatedAt': now,
    });

    return RollatorRecord(
      code: docRef.id,
      label: cleanedLabel == null || cleanedLabel.isEmpty ? null : cleanedLabel,
      linkedAccountIds: const [],
      createdAt: null,
      updatedAt: null,
    );
  }

  @override
  Future<RollatorClaimResult> claimCurrentUserToRollator(String rollatorCode) async {
    try {
      final uid = await _ensureAuthenticatedUid();

      final code = rollatorCode.trim();
      if (code.isEmpty) {
        return const RollatorClaimResult.failure('Rollator code cannot be empty.');
      }

      final docRef = _rollators.doc(code);
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(docRef);
        if (!snapshot.exists) {
          throw StateError('Rollator code not found.');
        }

        final record = RollatorRecord.fromSnapshot(snapshot);
        final updatedAccountIds = RollatorPolicy.claim(record.linkedAccountIds, uid);

        transaction.set(
          docRef,
          {
            'code': code,
            'label': record.label,
            'linkedAccountIds': updatedAccountIds,
            'createdAt': record.createdAt == null ? FieldValue.serverTimestamp() : Timestamp.fromDate(record.createdAt!),
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      });
      final record = await watchRollatorByCode(code).first;
      return RollatorClaimResult.success(record ?? RollatorRecord(code: code, label: null, linkedAccountIds: const []));
    } on StateError catch (error) {
      return RollatorClaimResult.failure(error.message);
    } catch (error) {
      final errStr = error.toString();
      if (errStr.contains('Failed to connect') || errStr.contains('SocketException') || errStr.contains('network') || errStr.contains('unavailable')) {
        return const RollatorClaimResult.failure('Koneksi internet gagal. Pastikan HP Anda sudah terputus dari WiFi perangkat (AP) dan terhubung kembali ke internet (WiFi rumah / paket data), lalu coba lagi.');
      }
      return RollatorClaimResult.failure(error.toString());
    }
  }

  @override
  Future<void> unlinkCurrentUserFromRollator(String rollatorCode) async {
    final code = rollatorCode.trim();
    if (code.isEmpty) {
      return;
    }

    final authUid = _auth.currentUser?.uid.trim();
    final uid = (authUid == null || authUid.isEmpty) ? _fallbackUid : authUid;
    if (uid == null || uid.isEmpty) {
      return;
    }

    final docRef = _rollators.doc(code);
    await _firestore.runTransaction((transaction) async {
      final snapshot = await transaction.get(docRef);
      if (!snapshot.exists) {
        return;
      }

      final record = RollatorRecord.fromSnapshot(snapshot);
      final updatedIds = RollatorPolicy
          .normalizeAccountIds(record.linkedAccountIds)
          .where((id) => id != uid)
          .toList(growable: false);

      transaction.set(
        docRef,
        {
          'linkedAccountIds': updatedIds,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    });
  }

  @override
  Stream<RollatorRecord?> watchRollatorByCode(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) {
      return Stream<RollatorRecord?>.value(null);
    }

    return _rollators.doc(code).snapshots().map((snapshot) {
      if (!snapshot.exists) {
        return null;
      }
      return RollatorRecord.fromSnapshot(snapshot);
    });
  }

  @override
  Stream<bool> watchSos(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<bool>.value(false);

    return _liveOrFirestore<bool>(
      // Realtime via MQTT
      mqtt: () => _mqttClient!.sosStream,
      // Fallback Firestore
      firestore: () => _rollators.doc(code).snapshots().map((snapshot) {
        final data = snapshot.data();
        return data?['sos'] == true;
      }),
    );
  }

  @override
  Future<void> clearSos(String rollatorCode) async {
    final code = rollatorCode.trim();
    if (code.isEmpty) return;
    await _rollators.doc(code).set(
      {'sos': false, 'sosClearedAt': FieldValue.serverTimestamp()},
      SetOptions(merge: true),
    );
  }

  @override
  Stream<List<SosHistoryEntry>> watchSosHistory(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<List<SosHistoryEntry>>.value(const []);
    return _rollators.doc(code).snapshots().map((snapshot) {
      final data = snapshot.data();
      final raw = data?['sosHistory'];
      if (raw is! List) return <SosHistoryEntry>[];
      final entries = raw
          .whereType<Map<String, dynamic>>()
          .map((e) => SosHistoryEntry.fromMap(e))
          .where((e) => e.timestamp != null)
          .toList()
        ..sort((a, b) => b.timestamp!.compareTo(a.timestamp!));
      return entries;
    });
  }

  @override
  Stream<bool> watchGas(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<bool>.value(false);

    return _liveOrFirestore<bool>(
      mqtt: () => _mqttClient!.gasStream,
      firestore: () => _rollators.doc(code).snapshots().map((snapshot) {
        return snapshot.data()?['gas'] == true;
      }),
    );
  }

  @override
  Stream<List<GasHistoryEntry>> watchGasHistory(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<List<GasHistoryEntry>>.value(const []);
    return _rollators
        .doc(code)
        .collection('gas')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((query) => query.docs
            .map((doc) => GasHistoryEntry.fromMap(doc.data()))
            .toList());
  }

  @override
  Stream<ImuStatus> watchImuStatus(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<ImuStatus>.value(ImuStatus.offline);

    return _liveOrFirestore<ImuStatus>(
      mqtt: () {
        ImuStatus? last;
        return _mqttClient!.imuStream.map((mqttData) {
          if (!mqttData.connected) return ImuStatus.offline;
          return _parseImuStatus(mqttData.status);
        }).where((status) {
          if (last == status) return false;
          last = status;
          return true;
        });
      },
      firestore: () {
        ImuStatus? last;
        return _rollators.doc(code).snapshots().map((snapshot) {
          final data = snapshot.data();
          if (data == null) return ImuStatus.offline;
          return _parseImuStatus(data['imu_status'] ?? data['imuStatus']);
        }).where((status) {
          if (last == status) return false;
          last = status;
          return true;
        });
      },
    );
  }

  @override
  Stream<ImuData> watchImuData(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<ImuData>.value(ImuData.offline());

    return _liveOrFirestore<ImuData>(
      mqtt: () {
        String? lastKey;
        return _mqttClient!.imuStream.map((mqttData) {
          if (!mqttData.connected) return ImuData.offline();
          return ImuData(
            status: _parseImuStatus(mqttData.status),
            berjalan: mqttData.walking,
            connected: mqttData.connected,
            pitch: mqttData.pitch,
            roll: mqttData.roll,
            motionScore: mqttData.motionScore,
            updatedAtMs: mqttData.deviceMillis,
            lastSeenWallClock: DateTime.now(),
          );
        }).where((imu) {
          final key = '${imu.connected}|${imu.status}|${imu.berjalan}|${imu.updatedAtMs}';
          if (lastKey == key) return false;
          lastKey = key;
          return true;
        });
      },
      firestore: () {
        String? lastKey;
        return _rollators.doc(code).snapshots().map((snapshot) {
          final data = snapshot.data();
          final hasImu = data != null &&
              (data.containsKey('imu_status') || data.containsKey('imuStatus') ||
               data.containsKey('imu_connected') || data.containsKey('imuConnected'));
          if (!hasImu) return ImuData.offline();
          return ImuData.fromMap(data);
        }).where((imu) {
          final key = '${imu.connected}|${imu.status}|${imu.berjalan}|${imu.updatedAtMs}';
          if (lastKey == key) return false;
          lastKey = key;
          return true;
        });
      },
    );
  }

  @override
  Stream<List<ImuHistoryEntry>> watchImuHistory(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<List<ImuHistoryEntry>>.value(const []);
    return _rollators
        .doc(code)
        .collection('imuHistory')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((query) {
      final entries = <ImuHistoryEntry>[];
      for (final doc in query.docs) {
        try {
          entries.add(ImuHistoryEntry.fromMap(doc.data()));
        } catch (_) {
          // skip dokumen korup
        }
      }
      return entries;
    });
  }

  @override
  Stream<int> watchWalkingTimeMinutesToday(String rollatorCode) {
    final code = rollatorCode.trim();
    if (code.isEmpty) return Stream<int>.value(0);

    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    return _rollators
        .doc(code)
        .collection('imuHistory')
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .where('timestamp', isLessThan: Timestamp.fromDate(endOfDay))
        .orderBy('timestamp')
        .snapshots()
        .map((query) {
      final entries = <ImuHistoryEntry>[];
      for (final doc in query.docs) {
        try {
          final e = ImuHistoryEntry.fromMap(doc.data());
          if (e.timestamp != null) entries.add(e);
        } catch (_) {}
      }
      return _calcWalkingMinutes(entries);
    });
  }

  /// Hitung total menit berjalan dari list ImuHistoryEntry hari ini.
  /// Pasangkan entry jalan→diam, jumlahkan durasinya.
  static int _calcWalkingMinutes(List<ImuHistoryEntry> entries) {
    // entries sudah diurutkan ascending oleh Firestore query
    int totalSeconds = 0;
    DateTime? walkStart;

    for (final entry in entries) {
      final t = entry.timestamp;
      if (t == null) continue;
      if (entry.status == ImuStatus.jalan && walkStart == null) {
        walkStart = t;
      } else if (entry.status != ImuStatus.jalan && walkStart != null) {
        final dur = t.difference(walkStart).inSeconds;
        if (dur >= 30) totalSeconds += dur;
        walkStart = null;
      }
    }
    // Sesi yang masih berjalan — tutup dengan waktu sekarang
    if (walkStart != null) {
      final dur = DateTime.now().difference(walkStart).inSeconds;
      if (dur >= 30) totalSeconds += dur;
    }

    return (totalSeconds / 60).floor();
  }
}

class RollatorRecord {
  const RollatorRecord({
    required this.code,
    required this.linkedAccountIds,
    this.label,
    this.createdAt,
    this.updatedAt,
    this.isOnline,
    this.sos,
    this.sosTriggeredAt,
  });

  final String code;
  final String? label;
  final List<String> linkedAccountIds;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  /// null = belum ada data dari firmware
  final bool? isOnline;
  /// true = tombol SOS sedang aktif
  final bool? sos;
  /// Waktu SOS terakhir ditekan
  final DateTime? sosTriggeredAt;

  factory RollatorRecord.fromSnapshot(DocumentSnapshot<Map<String, dynamic>> snapshot) {
    final data = snapshot.data() ?? const <String, dynamic>{};
    return RollatorRecord(
      code: (data['code'] as String? ?? snapshot.id).trim(),
      label: (data['label'] as String?)?.trim(),
      linkedAccountIds: RollatorPolicy.normalizeAccountIds(
        (data['linkedAccountIds'] as List<dynamic>? ?? const <dynamic>[]).whereType<String>(),
      ),
      createdAt: _timestampToDateTime(data['createdAt']),
      updatedAt: _timestampToDateTime(data['updatedAt']),
      isOnline: data['isOnline'] is bool ? data['isOnline'] as bool : false,
      sos: data['sos'] is bool ? data['sos'] as bool : null,
      sosTriggeredAt: _timestampToDateTime(data['sosTriggeredAt']),
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'code': code,
      'label': label,
      'linkedAccountIds': linkedAccountIds,
      'createdAt': createdAt == null ? null : Timestamp.fromDate(createdAt!),
      'updatedAt': updatedAt == null ? null : Timestamp.fromDate(updatedAt!),
    };
  }

  static DateTime? _timestampToDateTime(dynamic value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    return null;
  }
}

class RollatorClaimResult {
  const RollatorClaimResult.success(this.rollator)
      : success = true,
        message = 'Rollator linked successfully.';

  const RollatorClaimResult.failure(this.message)
      : success = false,
        rollator = null;

  final bool success;
  final String message;
  final RollatorRecord? rollator;
}

class SosHistoryEntry {
  const SosHistoryEntry({required this.sos, this.timestamp});

  final bool sos;
  final DateTime? timestamp;

  factory SosHistoryEntry.fromMap(Map<String, dynamic> map) {
    return SosHistoryEntry(
      sos: map['sos'] == true,
      timestamp: RollatorRecord._timestampToDateTime(map['timestamp']),
    );
  }
}

class GasHistoryEntry {
  const GasHistoryEntry({required this.status, this.timestamp});

  /// true = mulai bergerak, false = berhenti bergerak
  final bool status;
  final DateTime? timestamp;

  factory GasHistoryEntry.fromMap(Map<String, dynamic> map) {
    return GasHistoryEntry(
      status: map['status'] == true,
      timestamp: RollatorRecord._timestampToDateTime(map['timestamp']),
    );
  }
}

enum ImuStatus { jalan, diam, offline }

ImuStatus _parseImuStatus(dynamic raw) {
  switch (raw?.toString().trim().toLowerCase()) {
    case 'jalan':
      return ImuStatus.jalan;
    case 'diam':
      return ImuStatus.diam;
    default:
      return ImuStatus.offline;
  }
}

class ImuData {
  const ImuData({
    required this.status,
    required this.berjalan,
    required this.connected,
    this.pitch,
    this.roll,
    this.motionScore,
    this.updatedAtMs,
    this.lastSeenWallClock,
  });

  final ImuStatus status;
  final bool berjalan;
  final bool connected;
  final double? pitch;
  final double? roll;
  final double? motionScore;
  /// Milliseconds sejak boot ESP32 — BUKAN Unix epoch. Jangan parse sebagai DateTime.
  /// Update tiap ~120ms saat sensor aktif. Gunakan sebagai heartbeat:
  /// jika [lastSeenWallClock] tidak berubah >3 detik → sensor mungkin hang.
  final int? updatedAtMs;
  /// Wall-clock saat snapshot ini diterima app. Gunakan bersama [updatedAtMs]
  /// untuk deteksi sensor hang (bukan untuk display waktu ke user).
  final DateTime? lastSeenWallClock;

  /// True saat sensor terhubung dan ada data valid.
  bool get isAvailable => connected && status != ImuStatus.offline;

  /// True jika sensor aktif tapi tidak ada update >3 detik (kemungkinan hang).
  bool get isStale {
    if (!connected || lastSeenWallClock == null) return false;
    return DateTime.now().difference(lastSeenWallClock!).inSeconds > 3;
  }

  factory ImuData.offline() => const ImuData(
        status: ImuStatus.offline,
        berjalan: false,
        connected: false,
      );

  factory ImuData.fromMap(Map<String, dynamic> data) {
    // ESP32 firmware mengirim field dengan snake_case (imu_connected, imu_walking,
    // imu_status, imu_motion_score, imu_last_update_ms).
    // Fallback ke camelCase untuk kompatibilitas data lama.
    return ImuData(
      status: _parseImuStatus(data['imu_status'] ?? data['imuStatus']),
      berjalan: (data['imu_walking'] ?? data['imuBerjalan']) == true,
      connected: (data['imu_connected'] ?? data['imuConnected']) == true,
      pitch: ((data['imu_pitch'] ?? data['imuPitch']) as num?)?.toDouble(),
      roll: ((data['imu_roll'] ?? data['imuRoll']) as num?)?.toDouble(),
      motionScore: ((data['imu_motion_score'] ?? data['imuMotionScore']) as num?)?.toDouble(),
      updatedAtMs: (() {
        final v = data['imu_last_update_ms'] ?? data['imuUpdatedAtMs'];
        if (v is int) return v;
        if (v is num) return v.toInt();
        return null;
      })(),
      lastSeenWallClock: DateTime.now(),
    );
  }
}

class ImuHistoryEntry {
  const ImuHistoryEntry({
    required this.status,
    required this.walking,
    required this.connected,
    this.pitch,
    this.roll,
    this.motionScore,
    this.timestamp,
    this.deviceMillis,
  });

  final ImuStatus status;
  final bool walking;
  final bool connected;
  final double? pitch;
  final double? roll;
  final double? motionScore;
  /// Firestore server timestamp — UTC DateTime, aman dipakai sebagai waktu absolut.
  final DateTime? timestamp;
  /// Milliseconds sejak boot ESP32 — BUKAN Unix epoch. Jangan konversi ke DateTime.
  /// Nilai ini dari field [imu_status_changed_ms] di ESP32 firmware.
  /// Gunakan hanya untuk membandingkan urutan relatif antar event dalam satu sesi boot.
  final int? deviceMillis;

  factory ImuHistoryEntry.fromMap(Map<String, dynamic> map) {
    return ImuHistoryEntry(
      status: _parseImuStatus(map['imu_status'] ?? map['status']),
      walking: (map['imu_walking'] ?? map['walking']) == true,
      connected: (map['imu_connected'] ?? map['connected']) == true,
      pitch: ((map['imu_pitch'] ?? map['pitch']) as num?)?.toDouble(),
      roll: ((map['imu_roll'] ?? map['roll']) as num?)?.toDouble(),
      motionScore: ((map['imu_motion_score'] ?? map['motionScore']) as num?)?.toDouble(),
      timestamp: RollatorRecord._timestampToDateTime(map['timestamp']),
      // imu_status_changed_ms = ms since ESP32 boot, bukan Unix epoch
      deviceMillis: (() {
        final v = map['imu_status_changed_ms'] ?? map['deviceMillis'];
        if (v is int) return v;
        if (v is num) return v.toInt();
        return null;
      })(),
    );
  }
}
