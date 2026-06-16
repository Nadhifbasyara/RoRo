import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

/// MQTT client untuk event realtime dari perangkat RoRo.
/// 
/// Menggantikan polling Firestore untuk event cepat (gas, sos, imu status).
/// Firestore tetap dipakai untuk history/riwayat.
class RollatorMqttClient {
  RollatorMqttClient({
    required this.rollatorId,
    this.broker = '746434cf770c4a868dc6863ed27b6d0a.s1.eu.hivemq.cloud',
    this.port = 8883,
    this.username = 'robotrollator',
    this.password = 'Roro12345',
  }) {
    _client = MqttServerClient.withPort(broker, 'flutter_${rollatorId}_${DateTime.now().millisecondsSinceEpoch}', port);
    _client.logging(on: false);
    _client.keepAlivePeriod = 60;
    _client.onDisconnected = _onDisconnected;
    _client.onConnected = _onConnected;
    _client.autoReconnect = true;
    _client.secure = true;
    
    // TLS context untuk HiveMQ Cloud
    final context = SecurityContext.defaultContext;
    _client.securityContext = context;
  }

  final String rollatorId;
  final String broker;
  final int port;
  final String username;
  final String password;

  late MqttServerClient _client;
  
  // Stream controllers untuk tiap event
  final _gasController = StreamController<bool>.broadcast();
  final _sosController = StreamController<bool>.broadcast();
  final _imuController = StreamController<ImuMqttData>.broadcast();
  final _deviceStatusController = StreamController<bool>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();

  bool _isConnected = false;
  bool _isDisposed = false;

  // Nilai terakhir tiap topik. Karena pesan MQTT retained, broker mengirim
  // nilai terakhir saat subscribe — tapi StreamController.broadcast tidak
  // menyimpannya untuk listener yang datang belakangan (mis. saat user pindah
  // halaman setelah connect). Cache ini di-replay ke setiap listener baru
  // supaya indikator UI langsung sinkron, bukan menunggu publish berikutnya.
  bool? _lastGas;
  bool? _lastSos;
  ImuMqttData? _lastImu;
  bool? _lastDeviceStatus;

  /// Stream status gas (true = aktif, false = tidak aktif)
  Stream<bool> get gasStream => _seed(_gasController.stream, _lastGas);

  /// Stream status SOS (true = aktif, false = clear)
  Stream<bool> get sosStream => _seed(_sosController.stream, _lastSos);

  /// Stream data IMU lengkap
  Stream<ImuMqttData> get imuStream => _seed(_imuController.stream, _lastImu);

  /// Stream status perangkat (true = online, false = offline)
  Stream<bool> get deviceStatusStream =>
      _seed(_deviceStatusController.stream, _lastDeviceStatus);

  /// Prepend [seed] (nilai terakhir yang diketahui) ke [source] supaya listener
  /// baru langsung mendapat kondisi terkini tanpa menunggu pesan berikutnya.
  static Stream<T> _seed<T>(Stream<T> source, T? seed) async* {
    if (seed != null) yield seed;
    yield* source;
  }

  /// Stream status koneksi MQTT client (true = connected, false = disconnected)
  Stream<bool> get connectionStream => _connectionController.stream;

  /// Status koneksi saat ini
  bool get isConnected => _isConnected;

  /// Connect ke broker MQTT
  Future<bool> connect() async {
    if (_isDisposed) {
      return false;
    }

    try {
      final connMessage = MqttConnectMessage()
          .withClientIdentifier(_client.clientIdentifier)
          .authenticateAs(username, password)
          .startClean()
          .withWillQos(MqttQos.atMostOnce);
      
      _client.connectionMessage = connMessage;

      await _client.connect();

      if (_client.connectionStatus?.state == MqttConnectionState.connected) {
        _isConnected = true;
        _connectionController.add(true);
        
        // Subscribe ke semua topik rollator
        _subscribeToTopics();
        
        // Listen ke pesan masuk
        _client.updates?.listen(_onMessage);
        
        return true;
      } else {
        _isConnected = false;
        _connectionController.add(false);
        return false;
      }
    } catch (e) {
      _isConnected = false;
      _connectionController.add(false);
      return false;
    }
  }

  /// Subscribe ke semua topik untuk rollator ini
  void _subscribeToTopics() {
    if (_client.connectionStatus?.state != MqttConnectionState.connected) {
      return;
    }

    final topics = [
      'rollators/$rollatorId/gas',
      'rollators/$rollatorId/sos',
      'rollators/$rollatorId/imu',
      'rollators/$rollatorId/status',
    ];

    for (final topic in topics) {
      _client.subscribe(topic, MqttQos.atMostOnce);
    }
  }

  /// Handler pesan masuk
  void _onMessage(List<MqttReceivedMessage<MqttMessage>> messages) {
    if (_isDisposed) return;

    for (final msg in messages) {
      final topic = msg.topic;
      final payload = msg.payload as MqttPublishMessage;
      final message = MqttPublishPayload.bytesToStringAsString(payload.payload.message);

      try {
        final data = jsonDecode(message) as Map<String, dynamic>;
        
        if (topic.endsWith('/gas')) {
          final gas = data['gas'] as bool? ?? false;
          _lastGas = gas;
          _gasController.add(gas);
        } else if (topic.endsWith('/sos')) {
          final sos = data['sos'] as bool? ?? false;
          _lastSos = sos;
          _sosController.add(sos);
        } else if (topic.endsWith('/imu')) {
          final imuData = ImuMqttData.fromJson(data);
          _lastImu = imuData;
          _imuController.add(imuData);
        } else if (topic.endsWith('/status')) {
          final online = data['online'] as bool? ?? false;
          _lastDeviceStatus = online;
          _deviceStatusController.add(online);
        }
      } catch (e) {
        // Ignore parsing errors untuk pesan tidak valid
      }
    }
  }

  void _onConnected() {
    _isConnected = true;
    _connectionController.add(true);
  }

  void _onDisconnected() {
    _isConnected = false;
    _connectionController.add(false);
  }

  /// Disconnect dari broker
  void disconnect() {
    if (_isConnected) {
      _client.disconnect();
      _isConnected = false;
      _connectionController.add(false);
    }
  }

  /// Dispose resources
  void dispose() {
    _isDisposed = true;
    disconnect();
    _gasController.close();
    _sosController.close();
    _imuController.close();
    _deviceStatusController.close();
    _connectionController.close();
  }
}

/// Data IMU dari MQTT
class ImuMqttData {
  const ImuMqttData({
    required this.connected,
    required this.status,
    required this.walking,
    this.pitch,
    this.roll,
    this.motionScore,
    this.deviceMillis,
  });

  final bool connected;
  final String status; // "jalan", "diam", atau "offline"
  final bool walking;
  final double? pitch;
  final double? roll;
  final double? motionScore;
  final int? deviceMillis;

  factory ImuMqttData.fromJson(Map<String, dynamic> json) {
    return ImuMqttData(
      connected: json['connected'] as bool? ?? false,
      status: json['status'] as String? ?? 'offline',
      walking: json['walking'] as bool? ?? false,
      pitch: (json['pitch'] as num?)?.toDouble(),
      roll: (json['roll'] as num?)?.toDouble(),
      motionScore: (json['motionScore'] as num?)?.toDouble(),
      deviceMillis: json['deviceMillis'] as int?,
    );
  }

  factory ImuMqttData.offline() {
    return const ImuMqttData(
      connected: false,
      status: 'offline',
      walking: false,
    );
  }
}
