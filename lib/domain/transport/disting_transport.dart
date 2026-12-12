import 'dart:async';
import 'dart:typed_data';

/// Connection mode selectable on the device connection screen.
enum DistingConnectionMode { midi, ntBridge }

/// Connection lifecycle state of a [DistingTransport].
enum DistingTransportState {
  disconnected,
  connecting,
  connected,
  disconnecting,
}

/// Abstract bidirectional MIDI/SysEx transport to a single Disting NT endpoint.
///
/// Decouples [DistingMessageScheduler] and [DistingMidiManager] from
/// `flutter_midi_command` so the app can speak the same Disting NT SysEx
/// protocol over either local USB/DIN MIDI ports or an NT Bridge WebSocket
/// tunnel (`/nts/{name}/midi`).
abstract interface class DistingTransport {
  /// Scope object used to key endpoint-scoped coordination across reconnects
  /// (such as strict response attribution and SD-card file activity leases).
  Object get attributionScope;

  /// Stable identifier for this NT endpoint within [attributionScope].
  String get endpointId;

  /// Human-readable name describing the connected endpoint.
  String get displayName;

  /// Whether local USB bootloader firmware flashing is supported.
  bool get supportsFirmwareUpdate;

  /// Extra timeout headroom added to short per-request timeouts to account for
  /// transport latency (e.g. LAN/VPN jitter for NT Bridge; zero for local MIDI).
  Duration get requestTimeoutHeadroom;

  /// Minimum default request timeout appropriate for this transport.
  Duration get minimumDefaultTimeout;

  /// Current transport connection state.
  DistingTransportState get connectionState;

  /// Whether the transport is currently open and ready to exchange packets.
  bool get isConnected;

  /// Broadcast stream of transport connection state changes.
  Stream<DistingTransportState> get onConnectionStateChanged;

  /// Stream of incoming raw MIDI/SysEx packets belonging to this endpoint.
  ///
  /// Returns null only if the underlying transport exposes no receive stream.
  Stream<Uint8List>? get incomingPackets;

  /// Optional callback invoked when the underlying transport filters out a
  /// packet addressed to a different device (for MIDI diagnostics).
  set onWrongDevicePacket(void Function()? callback);

  /// Opens the underlying transport connection.
  Future<void> connect();

  /// Sends one complete MIDI/SysEx packet.
  void send(Uint8List data);

  /// Closes the underlying transport connection.
  Future<void> disconnect();

  /// Releases resources owned by this transport instance.
  void dispose();
}
