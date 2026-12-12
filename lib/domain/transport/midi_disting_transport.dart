import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';

/// [DistingTransport] backed by local MIDI ports via `flutter_midi_command`.
class MidiDistingTransport implements DistingTransport {
  MidiDistingTransport({
    required this.midiCommand,
    required this.inputDevice,
    required this.outputDevice,
  }) : _state = _initialState(inputDevice, outputDevice) {
    _inputStateSub = inputDevice.onConnectionStateChanged.listen(
      (_) => _syncStateFromDevices(),
    );
    if (outputDevice.id != inputDevice.id) {
      _outputStateSub = outputDevice.onConnectionStateChanged.listen(
        (_) => _syncStateFromDevices(),
      );
    }
  }

  final MidiCommand midiCommand;
  final MidiDevice inputDevice;
  final MidiDevice outputDevice;

  final StreamController<DistingTransportState> _stateController =
      StreamController<DistingTransportState>.broadcast();
  StreamSubscription<MidiConnectionState>? _inputStateSub;
  StreamSubscription<MidiConnectionState>? _outputStateSub;
  DistingTransportState _state;
  bool _disposed = false;

  void Function()? _onWrongDevicePacket;

  @override
  set onWrongDevicePacket(void Function()? callback) {
    _onWrongDevicePacket = callback;
  }

  static DistingTransportState _mapMidiState(MidiConnectionState state) =>
      switch (state) {
        MidiConnectionState.disconnected => DistingTransportState.disconnected,
        MidiConnectionState.connecting => DistingTransportState.connecting,
        MidiConnectionState.connected => DistingTransportState.connected,
        MidiConnectionState.disconnecting =>
          DistingTransportState.disconnecting,
      };

  static DistingTransportState _initialState(
    MidiDevice input,
    MidiDevice output,
  ) {
    if (input.id == output.id) {
      return _mapMidiState(input.connectionState);
    }
    if (input.connected && output.connected) {
      return DistingTransportState.connected;
    }
    if (input.connectionState == MidiConnectionState.connecting ||
        output.connectionState == MidiConnectionState.connecting) {
      return DistingTransportState.connecting;
    }
    if (input.connectionState == MidiConnectionState.disconnecting ||
        output.connectionState == MidiConnectionState.disconnecting) {
      return DistingTransportState.disconnecting;
    }
    return DistingTransportState.disconnected;
  }

  void _syncStateFromDevices() {
    if (_disposed) return;
    final next = _initialState(inputDevice, outputDevice);
    if (next == _state) return;
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  @override
  Object get attributionScope => midiCommand;

  @override
  String get endpointId => inputDevice.id;

  @override
  String get displayName => inputDevice.name;

  @override
  bool get supportsFirmwareUpdate => true;

  @override
  Duration get requestTimeoutHeadroom => Duration.zero;

  @override
  Duration get minimumDefaultTimeout => Duration.zero;

  @override
  DistingTransportState get connectionState => _state;

  @override
  bool get isConnected => _state == DistingTransportState.connected;

  @override
  Stream<DistingTransportState> get onConnectionStateChanged =>
      _stateController.stream;

  @override
  Stream<Uint8List>? get incomingPackets {
    final stream = midiCommand.onMidiPacketReceived;
    if (stream == null) return null;
    return stream
        .where((packet) {
          if (packet.device.id != inputDevice.id) {
            _onWrongDevicePacket?.call();
            return false;
          }
          return true;
        })
        .map((packet) => packet.data);
  }

  @override
  Future<void> connect() async {
    await midiCommand.connectToDevice(inputDevice);
    if (outputDevice.id != inputDevice.id) {
      try {
        await midiCommand.connectToDevice(outputDevice);
      } catch (_) {
        try {
          midiCommand.disconnectDevice(inputDevice);
        } catch (_) {}
        rethrow;
      }
    }
    _syncStateFromDevices();
  }

  @override
  void send(Uint8List data) {
    midiCommand.sendData(data, deviceId: outputDevice.id);
  }

  @override
  Future<void> disconnect() {
    Object? firstError;
    try {
      midiCommand.disconnectDevice(inputDevice);
    } catch (e) {
      firstError = e;
    }
    if (outputDevice.id != inputDevice.id) {
      try {
        midiCommand.disconnectDevice(outputDevice);
      } catch (e) {
        firstError ??= e;
      }
    }
    _syncStateFromDevices();
    if (firstError != null) {
      return Future<void>.error(firstError);
    }
    return Future<void>.value();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _inputStateSub?.cancel();
    _inputStateSub = null;
    _outputStateSub?.cancel();
    _outputStateSub = null;
    _onWrongDevicePacket = null;
    _stateController.close();
  }
}
