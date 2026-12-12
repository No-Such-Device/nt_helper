import 'dart:async';
import 'dart:io';

import 'package:nt_helper/models/module_settings.dart';
import 'package:nt_helper/domain/sysex/module_settings_codec.dart';

import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:nt_helper/domain/patch_map/patch_map_client.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:path/path.dart' as p;
import 'package:nt_helper/db/daos/presets_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_message_scheduler.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/disting_request_control.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/memory_query_input.dart';
import 'package:nt_helper/domain/request_key.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';
import 'package:nt_helper/domain/sd_card_file_activity.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/midi_disting_transport.dart';
import 'package:nt_helper/domain/sysex/requests/add_algorithm.dart';
import 'package:nt_helper/domain/sysex/requests/execute_lua.dart';
import 'package:nt_helper/domain/sysex/requests/install_lua.dart';
import 'package:nt_helper/domain/sysex/requests/load_plugin.dart';
import 'package:nt_helper/domain/sysex/requests/load_preset.dart';
import 'package:nt_helper/domain/sysex/requests/move_algorithm.dart';
import 'package:nt_helper/domain/sysex/requests/new_preset.dart';
import 'package:nt_helper/domain/sysex/requests/remove_algorithm.dart';
import 'package:nt_helper/domain/sysex/requests/respecify_algorithm.dart';
import 'package:nt_helper/domain/sysex/requests/remote_command.dart';
import 'package:nt_helper/models/remote_action.dart';
import 'package:nt_helper/domain/sysex/requests/request_all_parameter_values.dart';
import 'package:nt_helper/domain/sysex/requests/request_algorithm_guid.dart';
import 'package:nt_helper/domain/sysex/requests/request_algorithm_info.dart';
import 'package:nt_helper/domain/sysex/requests/request_mappings.dart';
import 'package:nt_helper/domain/sysex/requests/request_memory_usage.dart';
import 'package:nt_helper/domain/sysex/requests/request_num_algorithms.dart';
import 'package:nt_helper/domain/sysex/requests/request_num_algorithms_in_preset.dart';
import 'package:nt_helper/domain/sysex/requests/request_number_of_parameters.dart';
import 'package:nt_helper/domain/sysex/requests/request_parameter_enum_strings.dart';
import 'package:nt_helper/domain/sysex/requests/request_parameter_info.dart';
import 'package:nt_helper/domain/sysex/requests/request_parameter_pages.dart';
import 'package:nt_helper/domain/sysex/requests/request_parameter_value.dart';
import 'package:nt_helper/domain/sysex/requests/request_parameter_value_string.dart';
import 'package:nt_helper/domain/sysex/requests/request_output_mode_usage.dart';
import 'package:nt_helper/domain/sysex/requests/request_preset_name.dart';
import 'package:nt_helper/domain/sysex/requests/request_preset_data.dart';
import 'package:nt_helper/domain/sysex/requests/set_bus_name.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/requests/request_routing_information.dart';
import 'package:nt_helper/domain/sysex/requests/request_unit_strings.dart';
import 'package:nt_helper/domain/sysex/requests/request_version_string.dart';
import 'package:nt_helper/domain/sysex/requests/save_preset.dart';
import 'package:nt_helper/domain/sysex/requests/set_cv_mapping.dart';
import 'package:nt_helper/domain/sysex/requests/set_display_mode.dart';
import 'package:nt_helper/domain/sysex/requests/set_focus.dart';
import 'package:nt_helper/domain/sysex/requests/set_i2c_mapping.dart';
import 'package:nt_helper/domain/sysex/requests/set_midi_mapping.dart';
import 'package:nt_helper/domain/sysex/requests/set_parameter_value.dart';
import 'package:nt_helper/domain/sysex/requests/set_parameter_string.dart';
import 'package:nt_helper/domain/sysex/requests/set_algorithm_visual_style.dart';
import 'package:nt_helper/domain/sysex/requests/set_performance_page_message.dart';
import 'package:nt_helper/domain/sysex/requests/request_perf_page_item.dart';
import 'package:nt_helper/domain/sysex/requests/set_perf_page_item.dart';
import 'package:nt_helper/domain/sysex/requests/set_preset_name.dart';
import 'package:nt_helper/domain/sysex/requests/set_real_time_clock.dart';
import 'package:nt_helper/domain/sysex/requests/set_slot_name.dart';
import 'package:nt_helper/domain/sysex/requests/enter_bootloader.dart';
import 'package:nt_helper/domain/sysex/requests/enter_usb_mass_storage.dart';
import 'package:nt_helper/domain/sysex/requests/request_reboot.dart';
import 'package:nt_helper/domain/sysex/requests/take_screenshot.dart';
import 'package:nt_helper/domain/sysex/requests/wake.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/models/performance_page_item.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/domain/sysex/requests/request_directory_listing.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_download.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_delete.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_rename.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_upload.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_upload_chunk.dart';
import 'package:nt_helper/domain/sysex/requests/request_directory_create.dart';
import 'package:nt_helper/domain/sysex/requests/request_rescan_plugins.dart';
import 'package:nt_helper/domain/sysex/requests/request_remount_sd.dart';
import 'package:nt_helper/domain/sysex/requests/request_scl_file.dart';
import 'package:nt_helper/domain/sysex/requests/request_kbm_file.dart';
import 'package:nt_helper/domain/sysex/requests/request_cpu_usage.dart';
import 'package:nt_helper/models/cpu_usage.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/memory_usage.dart';
import 'package:nt_helper/models/sd_card_file_system.dart';
import 'package:nt_helper/models/slot_count_info.dart';

/// Abstract interface for Disting MIDI communication.

class DistingMidiManager
    implements
        IDistingMidiManager,
        SlotCountInfoProvider,
        AlgorithmCatalogTransport,
        AlgorithmVisualStyleWriter,
        AlgorithmRespecificationWriter,
        RemoteControlWriter,
        ModuleSettingsTransport,
        BusNamesReader,
        BusNamesWriter,
        UsbMassStorageSwitch,
        PatchMapTransport,
        SdCardFileActivityOwner {
  @override
  Future<Uint8List> exchangePatchMessage(
    Uint8List request,
    bool Function(Uint8List) matches,
  ) => _scheduler.sendPluginRequest(request, matches);

  ModuleSettingsTree? _settingsTree;
  final Map<int, ModuleSettingInfo> _settingsInfo = {};
  final Set<int> _settingsRead = {};
  Future<void> _settingsTail = Future.value();

  Future<T> _settingsTransaction<T>(Future<T> Function() operation) {
    final result = _settingsTail.then((_) => operation());
    _settingsTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _settingsQuery<T>(
    int command,
    DistingNTRespMessageType response,
    DistingRequestCancellation cancellation, {
    int? id,
  }) async {
    final result = await _scheduler.sendRequest<T>(
      ModuleSettingsCodec.packet(
        sysExId,
        command,
        id == null ? [] : ModuleSettingsCodec.settingId(id),
      ),
      RequestKey(sysExId: sysExId, messageType: response, settingId: id),
      maxRetries: 1,
      // A 1024-byte response alone takes about 330ms over DIN MIDI.
      timeout: _scheduler.defaultTimeout < const Duration(seconds: 1)
          ? const Duration(seconds: 1)
          : _scheduler.defaultTimeout,
      attributionPolicy: ResponseAttributionPolicy.failWhenAmbiguous,
      cancellation: cancellation,
    );
    if (result == null) {
      throw StateError(
        'No settings response. Earlier betas may not support NT Settings.',
      );
    }
    return result;
  }

  @override
  Future<ModuleSettingsTree> discoverModuleSettings(
    DistingRequestCancellation cancellation,
  ) => _settingsTransaction(() async {
    _settingsTree = null;
    _settingsInfo.clear();
    _settingsRead.clear();
    final tree = await _settingsQuery<ModuleSettingsTree>(
      0x63,
      DistingNTRespMessageType.respSettingsGroups,
      cancellation,
    );
    if (cancellation.isCancelled) {
      throw const DistingRequestCancelledException();
    }
    _settingsTree = tree;
    return tree;
  });

  void _requireSettingsId(int id) {
    if (!(_settingsTree?.settingIds.contains(id) ?? false)) {
      throw StateError('Discover a supported settings hierarchy first.');
    }
  }

  @override
  Future<ModuleSettingInfo> requestModuleSettingInfo(
    int id,
    DistingRequestCancellation cancellation,
  ) => _settingsTransaction(() async {
    _requireSettingsId(id);
    final info = await _settingsQuery<ModuleSettingInfo>(
      0x64,
      DistingNTRespMessageType.respSettingInfo,
      cancellation,
      id: id,
    );
    if (info.id != id) throw const FormatException('Wrong setting metadata.');
    _settingsInfo[id] = info;
    return info;
  });

  Future<ModuleSettingValue> _readModuleSetting(
    int id,
    DistingRequestCancellation cancellation,
  ) async {
    _requireSettingsId(id);
    final info = _settingsInfo[id];
    if (info == null) throw StateError('Read setting metadata first.');
    final bytes = await _settingsQuery<Uint8List>(
      0x65,
      DistingNTRespMessageType.respSettingValue,
      cancellation,
      id: id,
    );
    final value = ModuleSettingsCodec.value(bytes, info);
    _settingsRead.add(id);
    return value;
  }

  @override
  Future<ModuleSettingValue> requestModuleSettingValue(
    int id,
    DistingRequestCancellation cancellation,
  ) => _settingsTransaction(() => _readModuleSetting(id, cancellation));

  void _requireSettingsSnapshot() {
    if (_settingsTree == null ||
        !_settingsTree!.settingIds.every(_settingsRead.contains)) {
      throw StateError(
        'Read the complete settings snapshot before changing settings.',
      );
    }
  }

  @override
  Future<ModuleSettingValue> writeModuleSetting(
    int id,
    ModuleSettingValue value,
    DistingRequestCancellation cancellation,
  ) => _settingsTransaction(() async {
    _requireSettingsSnapshot();
    _requireSettingsId(id);
    final info = _settingsInfo[id]!;
    final payload = ModuleSettingsCodec.write(info, value);
    // Fail before mutating if a prior same-ID query left ambiguous reply debt.
    try {
      await _readModuleSetting(id, cancellation);
    } catch (error) {
      throw ModuleSettingWriteException(
        id,
        ModuleSettingWritePhase.beforeSend,
        error,
      );
    }
    try {
      await _scheduler.sendRequest<void>(
        ModuleSettingsCodec.packet(sysExId, 0x66, payload),
        RequestKey(sysExId: sysExId),
        responseExpectation: ResponseExpectation.none,
        replayPolicy: RequestReplayPolicy.never,
        cancellation: cancellation,
        preflight: _requireSettingsSnapshot,
      );
    } catch (error) {
      throw ModuleSettingWriteException(
        id,
        ModuleSettingWritePhase.send,
        error,
      );
    }
    // Match the maintained editor's settling interval, not its reply budget.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    try {
      return await _readModuleSetting(id, cancellation);
    } catch (error) {
      throw ModuleSettingWriteException(
        id,
        ModuleSettingWritePhase.readback,
        error,
      );
    }
  });

  @override
  Future<void> sendModuleSettingsAction(
    int action,
    DistingRequestCancellation cancellation,
  ) => _settingsTransaction(() async {
    if (action != 0 && action != 2) {
      throw UnsupportedError('Only commit and revert are supported.');
    }
    _requireSettingsSnapshot();
    await _scheduler.sendRequest<void>(
      ModuleSettingsCodec.packet(sysExId, 0x67, [action]),
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
      replayPolicy: RequestReplayPolicy.never,
      cancellation: cancellation,
      preflight: _requireSettingsSnapshot,
    );
    if (action == 2) _settingsRead.clear();
  });

  // Implement interface
  final DistingTransport _transport;
  final bool _disposeOwnedTransport;
  final DistingMessageScheduler _scheduler;
  @override
  final SdCardFileActivity fileActivity;
  final int sysExId;
  String? _firmwareVersion;

  String get endpointId => _transport.endpointId;
  bool get supportsFirmwareUpdate => _transport.supportsFirmwareUpdate;

  DistingMidiManager({
    required MidiCommand midiCommand,
    required MidiDevice inputDevice,
    required MidiDevice outputDevice,
    required int sysExId,
  }) : this.fromTransport(
         transport: MidiDistingTransport(
           midiCommand: midiCommand,
           inputDevice: inputDevice,
           outputDevice: outputDevice,
         ),
         sysExId: sysExId,
         ownsTransport: true,
       );

  DistingMidiManager.fromTransport({
    required DistingTransport transport,
    required this.sysExId,
    bool ownsTransport = false,
  }) : _transport = transport,
       _disposeOwnedTransport = ownsTransport,
       fileActivity = SdCardFileActivity.forEndpoint(
         transport.attributionScope,
         transport.endpointId,
         sysExId,
       ),
       _scheduler = DistingMessageScheduler.fromTransport(
         transport: transport,
         sysExId: sysExId,
         messageInterval: Duration(
           milliseconds: SettingsService().interMessageDelay,
         ),
         defaultTimeout: Duration(
           milliseconds: SettingsService().requestTimeout,
         ),
         defaultRetryDelay:
             Duration(milliseconds: SettingsService().interMessageDelay) * 2,
       );

  Future<void> _checkSdCardSupport() async {
    _firmwareVersion ??= await requestVersionString();
    final version = FirmwareVersion(_firmwareVersion ?? '');
    if (!version.hasSdCardSupport) {
      throw UnsupportedError(
        'SD Card operations require firmware version 1.10 or higher. Found $_firmwareVersion',
      );
    }
  }

  /// SD-card requests queued or awaiting their reply.
  int _sdRequestsPending = 0;

  /// When an SD-card request or preset save last started or finished. A
  /// multi-request transfer (a chunked upload, a backup) pauses between its
  /// requests, so the card counts as in use for [sdCardQuietPeriod] after.
  DateTime? _sdCardLastUsed;

  static const sdCardQuietPeriod = Duration(seconds: 2);

  void _markSdCardUsed() => _sdCardLastUsed = clock.now();

  bool get _sdCardInUse {
    final lastUsed = _sdCardLastUsed;
    return _sdRequestsPending > 0 ||
        fileActivity.value.isNotEmpty ||
        (lastUsed != null &&
            clock.now().difference(lastUsed) < sdCardQuietPeriod);
  }

  Future<T?> _sendSdRequest<T>(
    Uint8List packet,
    SdCardOperation operation, {
    ResponseExpectation responseExpectation = ResponseExpectation.required,
    void Function()? preflight,
    DistingRequestCancellation? cancellation,
    int? downloadBytes,
  }) {
    _sdRequestsPending++;
    _markSdCardUsed();
    final request = _scheduler.sendRequest<T>(
      packet,
      RequestKey(
        sysExId: sysExId,
        messageType: DistingNTRespMessageType.respDirectoryListing,
        sdCardOperation: operation,
      ),
      responseExpectation: responseExpectation,
      timeout: const Duration(seconds: 10),
      // SD replies have no request identifier. Retrying can leave duplicate
      // acknowledgements that are indistinguishable from a later request.
      maxRetries: 1,
      attributionPolicy: ResponseAttributionPolicy.failWhenAmbiguous,
      replayPolicy: RequestReplayPolicy.never,
      preflight: preflight,
      cancellation: cancellation,
      downloadBytes: downloadBytes,
    );
    return request.whenComplete(() {
      _sdRequestsPending--;
      _markSdCardUsed();
    });
  }

  @override
  void dispose() => _dispose();

  void disposeAfterDarwinEndpointRemoval() =>
      _dispose(darwinEndpointsRemoved: true);

  void _dispose({bool darwinEndpointsRemoved = false}) {
    _scheduler.clearCcCallback();
    _scheduler.dispose(darwinEndpointsRemoved: darwinEndpointsRemoved);
    if (_disposeOwnedTransport) {
      _transport.dispose();
    }
  }

  @override
  void setCcCallback(void Function(int channel, int cc, int value)? callback) {
    if (callback != null) {
      _scheduler.setCcCallback(callback);
    } else {
      _scheduler.clearCcCallback();
    }
  }

  @override
  void clearCcCallback() {
    _scheduler.clearCcCallback();
  }

  /// Sends a screenshot request and waits for the screenshot response
  // void requestScreenshot() async {
  //   _sendSysExMessage(DistingNT.encodeTakeScreenshot(sysExId));
  // }

  /// Sets the real-time clock
  Future<void> setRealTimeClock(int unixTimeSeconds) async {
    final message = SetRealTimeClockMessage(
      sysExId: sysExId,
      unixTimeSeconds: unixTimeSeconds,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);
    return await _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<String?> requestVersionString({
    DistingRequestCancellation? cancellation,
  }) async {
    final message = RequestVersionStringMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respMessage,
    );

    final version = await _scheduler.sendRequest<String>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
      cancellation: cancellation,
    );
    if (version != null) _firmwareVersion = version;
    return version;
  }

  /// The firmware version whose `59` directory listed bus names.
  String? _busNamesFirmware;

  /// How many names the module reported for [_busNamesFirmware].
  int? _busNameCount;

  /// Whether the firmware offers bus names, asking for its version and the
  /// preset data directory when they are not known yet.
  Future<bool> _offersBusNames() async {
    final firmware = _firmwareVersion ?? await _requestVersionOnce();
    if (firmware == null || !FirmwareVersion(firmware).hasPresetData) {
      return false;
    }
    if (_busNamesFirmware != firmware) {
      final directory = await _requestPresetData(
        RequestPresetDataMessage.directory(sysExId: sysExId),
      );
      if (directory is! PresetDataDirectory || !directory.hasBusNames) {
        return false;
      }
      _busNamesFirmware = firmware;
      _busNameCount = null;
    }
    return true;
  }

  @override
  Future<List<String>?> requestBusNames() async {
    if (!await _offersBusNames()) return null;
    final reply = await _requestPresetData(
      RequestPresetDataMessage.busNames(sysExId: sysExId),
    );
    if (reply is! BusNamesReply) return null;
    _busNameCount = reply.names.length;
    return reply.names;
  }

  @override
  Future<void> setBusName(int bus, String name) async {
    final problem = PresetDataCodec.busNameProblem(name);
    if (problem != null) {
      throw BusNameRefused(BusNameRefusalReason.invalidName, problem);
    }
    if (!await _offersBusNames()) {
      throw const BusNameRefused(
        BusNameRefusalReason.unsupported,
        'Bus names need firmware 1.21 or later.',
      );
    }
    final count = _busNameCount ?? (await requestBusNames())?.length;
    if (count == null) {
      throw const BusNameRefused(
        BusNameRefusalReason.unsupported,
        'The module did not report its bus names.',
      );
    }
    if (bus < 1 || bus > count) {
      throw BusNameRefused(
        BusNameRefusalReason.busOutOfRange,
        'Bus $bus is not one of the module\'s $count buses.',
      );
    }
    await _scheduler.sendRequest<void>(
      SetBusNameMessage(sysExId: sysExId, bus: bus, name: name).encode(),
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
    );
  }

  /// A single attempt at the version string; null when there is no answer.
  Future<String?> _requestVersionOnce() async {
    try {
      final version = await _scheduler.sendRequest<String>(
        RequestVersionStringMessage(sysExId: sysExId).encode(),
        RequestKey(
          sysExId: sysExId,
          messageType: DistingNTRespMessageType.respMessage,
        ),
        responseExpectation: ResponseExpectation.optional,
        maxRetries: 1,
      );
      if (version != null) _firmwareVersion = version;
      return version;
    } catch (_) {
      return null;
    }
  }

  Future<PresetDataReply?> _requestPresetData(
    RequestPresetDataMessage message,
  ) => _scheduler.sendRequest<PresetDataReply>(
    message.encode(),
    RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respPresetData,
      presetDataKind: message.kind,
    ),
    responseExpectation: ResponseExpectation.optional,
    maxRetries: 1,
    // 64 names can fill most of a 1024-byte reply, about 330ms over DIN MIDI.
    timeout: _scheduler.defaultTimeout < const Duration(seconds: 1)
        ? const Duration(seconds: 1)
        : _scheduler.defaultTimeout,
  );

  @override
  Future<int?> requestNumberOfAlgorithms({
    DistingRequestCancellation? cancellation,
  }) async {
    final message = RequestNumAlgorithmsMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respNumAlgorithms,
    );

    return await _scheduler.sendRequest<int>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
      cancellation: cancellation,
    );
  }

  @override
  Future<int?> requestNumAlgorithmsInPreset({
    Duration? timeout,
    int? maxRetries,
  }) async {
    final info = await requestSlotCountInfo(
      timeout: timeout,
      maxRetries: maxRetries,
    );
    return info?.slotCount;
  }

  @override
  Future<SlotCountInfo?> requestSlotCountInfo({
    Duration? timeout,
    int? maxRetries,
  }) async {
    final message = RequestNumAlgorithmsInPresetMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respNumAlgorithmsInPreset,
    );
    return await _scheduler.sendRequest<SlotCountInfo>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
      timeout: timeout,
      maxRetries: maxRetries,
    );
  }

  @override
  Future<AlgorithmInfo?> requestAlgorithmInfo(
    int algorithmIndex, {
    DistingRequestCancellation? cancellation,
  }) async {
    final message = RequestAlgorithmInfoMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respAlgorithmInfo,
      libraryIndex: algorithmIndex,
    );
    return await _scheduler.sendRequest<AlgorithmInfo>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
      cancellation: cancellation,
    );
  }

  @override
  Future<String?> requestPresetName() async {
    final message = RequestPresetNameMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respPresetName,
    );
    return await _scheduler.sendRequest<String>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<NumParameters?> requestNumberOfParameters(int algorithmIndex) async {
    final message = RequestNumberOfParametersMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      messageType: DistingNTRespMessageType.respNumParameters,
    );
    return await _scheduler.sendRequest<NumParameters>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<ParameterInfo?> requestParameterInfo(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestParameterInfoMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      messageType: DistingNTRespMessageType.respParameterInfo,
    );
    return await _scheduler.sendRequest<ParameterInfo>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<ParameterValue?> requestParameterValue(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestParameterValueMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      messageType: DistingNTRespMessageType.respParameterValue,
    );
    return await _scheduler.sendRequest<ParameterValue>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<List<String>?> requestUnitStrings() async {
    final message = RequestUnitStringsMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respUnitStrings,
    );
    return await _scheduler.sendRequest<List<String>>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<ParameterEnumStrings?> requestParameterEnumStrings(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestParameterEnumStringsMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respEnumStrings,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );

    // `optional` => no error if no response arrives within the timeout.
    // Reduced retries because firmware has bugs with some algorithms (e.g., Macro Oscillator)
    // where enum strings requests may not get responses.
    return await _scheduler.sendRequest<ParameterEnumStrings>(
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
      maxRetries: 2,
      timeout: const Duration(milliseconds: 100),
    );
  }

  @override
  Future<Mapping?> requestMappings(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestMappingsMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respMapping,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );

    // `optional` => no error if no response arrives within the timeout.
    // Reduced retries because some algorithms have firmware bugs.
    return await _scheduler.sendRequest<Mapping>(
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
      maxRetries: 2,
      timeout: const Duration(milliseconds: 100),
    );
  }

  @override
  Future<ParameterValueString?> requestParameterValueString(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestParameterValueStringMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respParameterValueString,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );

    // Fire-and-forget: not all string-type parameters respond.
    // No retries - accept null gracefully for non-responding params.
    // Short timeout since real responses arrive in ~1-2ms.
    return await _scheduler.sendRequest<ParameterValueString>(
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
      timeout: const Duration(milliseconds: 20),
      maxRetries: 0,
    );
  }

  @override
  Future<Algorithm?> requestAlgorithmGuid(
    int algorithmIndex, {
    Duration? timeout,
    int? maxRetries,
    DistingRequestCancellation? cancellation,
    bool rejectAmbiguousResponse = false,
  }) async {
    final message = RequestAlgorithmGuidMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respAlgorithm,
      algorithmIndex: algorithmIndex,
    );

    return await _scheduler.sendRequest<Algorithm>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
      timeout: timeout,
      maxRetries: maxRetries,
      attributionPolicy: rejectAmbiguousResponse
          ? ResponseAttributionPolicy.rejectAmbiguousResponse
          : ResponseAttributionPolicy.bestEffort,
      cancellation: cancellation,
    );
  }

  @override
  Future<OutputModeUsage?> requestOutputModeUsage(
    int algorithmIndex,
    int parameterNumber,
  ) async {
    final message = RequestOutputModeUsageMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respOutputModeUsage,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );

    // Reduced retries because some algorithms don't support this
    return await _scheduler.sendRequest<OutputModeUsage>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<AllParameterValues?> requestAllParameterValues(
    int algorithmIndex,
  ) async {
    final message = RequestAllParameterValuesMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respAllParameterValues,
      algorithmIndex: algorithmIndex,
    );

    return await _scheduler.sendRequest<AllParameterValues>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<void> setParameterValue(
    int algorithmIndex,
    int parameterNumber,
    int value,
  ) {
    final message = SetParameterValueMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      value: value,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> setParameterString(
    int algorithmIndex,
    int parameterNumber,
    String value,
  ) {
    final message = SetParameterStringMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      value: value,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<String?> executeLua(String luaScript) async {
    final message = ExecuteLuaMessage(sysExId: sysExId, luaScript: luaScript);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respLuaOutput,
    );

    return await _scheduler.sendRequest<String>(
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
    );
  }

  @override
  Future<String?> installLua(int algorithmIndex, String luaScript) async {
    final message = InstallLuaMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      luaScript: luaScript,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respLuaOutput,
    );

    return await _scheduler.sendRequest<String>(
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
    );
  }

  @override
  Future<void> requestWake() {
    final message = WakeMessage(sysExId: sysExId);
    final packet = message.encode();
    return _scheduler.sendRequest<void>(
      packet,
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestReboot() {
    final message = RebootMessage(sysExId: sysExId);
    final packet = message.encode();
    return _scheduler.sendRequest<void>(
      packet,
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestEnterBootloader() {
    final message = EnterBootloaderMessage(sysExId: sysExId);
    final packet = message.encode();
    return _scheduler.sendRequest<void>(
      packet,
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
    );
  }

  Future<void>? _usbMassStorageRequest;

  static const _sdCardBusy = UsbMassStorageRefused(
    UsbMassStorageRefusalReason.sdCardBusy,
    'The SD card is in use. Wait for the file transfer or save to finish, '
    'then try again.',
  );

  void _requireSdCardIdle() {
    if (_sdCardInUse) throw _sdCardBusy;
  }

  @override
  Future<void> requestUsbMassStorage() {
    if (_usbMassStorageRequest != null) {
      return Future.error(
        const UsbMassStorageRefused(
          UsbMassStorageRefusalReason.inProgress,
          'USB mass storage mode is already being requested.',
        ),
      );
    }
    final request = _requestUsbMassStorage();
    _usbMassStorageRequest = request;
    return request.whenComplete(() {
      if (identical(_usbMassStorageRequest, request)) {
        _usbMassStorageRequest = null;
      }
    });
  }

  Future<void> _requestUsbMassStorage() async {
    _requireSdCardIdle();
    final firmware = _firmwareVersion ?? await _requestVersionOnce();
    if (firmware == null) {
      throw const UsbMassStorageRefused(
        UsbMassStorageRefusalReason.unsupported,
        'The module did not report its firmware version.',
      );
    }
    if (!FirmwareVersion(firmware).hasUsbMassStorage) {
      throw const UsbMassStorageRefused(
        UsbMassStorageRefusalReason.unsupported,
        'USB mass storage mode needs firmware 1.21 or later.',
      );
    }
    _requireSdCardIdle();
    await _scheduler.sendRequest<void>(
      EnterUsbMassStorageMessage(sysExId: sysExId).encode(),
      RequestKey(sysExId: sysExId),
      responseExpectation: ResponseExpectation.none,
      replayPolicy: RequestReplayPolicy.never,
      preflight: _requireSdCardIdle,
    );
  }

  @override
  Future<void> requestAddAlgorithm(
    AlgorithmInfo algorithm,
    List<int> specifications,
  ) {
    final message = AddAlgorithmMessage(
      sysExId: sysExId,
      guid: algorithm.guid,
      specifications: specifications,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestRemoveAlgorithm(int algorithmIndex) {
    final message = RemoveAlgorithmMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestRespecifyAlgorithm(
    int algorithmIndex,
    List<int> specifications,
  ) {
    final message = RespecifyAlgorithmMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      specifications: specifications,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
      maxRetries: 1,
    );
  }

  @override
  Future<void> requestLoadPlugin(String guid) {
    final message = LoadPluginMessage(sysExId: sysExId, guid: guid);
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSetFocus(int algorithmIndex, int parameterNumber) {
    final message = SetFocusMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSetPresetName(String newName) {
    final message = SetPresetNameMessage(sysExId: sysExId, newName: newName);
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSavePreset({int option = 0}) {
    final message = SavePresetMessage(sysExId: sysExId, option: 2);
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    // The module does not say when it has written the preset.
    _markSdCardUsed();
    final request = _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
    return request.whenComplete(_markSdCardUsed);
  }

  @override
  Future<void> requestMoveAlgorithmUp(int algorithmIndex) {
    final message = MoveAlgorithmMessage(
      sysExId: sysExId,
      fromIndex: algorithmIndex,
      toIndex: algorithmIndex - 1,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestMoveAlgorithmDown(int algorithmIndex) {
    final message = MoveAlgorithmMessage(
      sysExId: sysExId,
      fromIndex: algorithmIndex,
      toIndex: algorithmIndex + 1,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<Uint8List?> encodeTakeScreenshot() {
    final message = TakeScreenshotMessage(
      sysExId: sysExId,
      runLengthEncoded: FirmwareVersion(_firmwareVersion ?? '')
          .hasRleScreenshots,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respScreenshot,
    );

    return _scheduler.sendRequest<Uint8List>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<void> requestNewPreset() {
    final message = NewPresetMessage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestLoadPreset(String presetName, bool append) {
    fileActivity.requireAvailable(presetName, preset: true);
    final message = LoadPresetMessage(
      sysExId: sysExId,
      presetName: presetName,
      append: append,
    );
    final packet = message.encode();

    final key = RequestKey(sysExId: sysExId);
    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
      preflight: () => fileActivity.requireAvailable(presetName, preset: true),
    );
  }

  @override
  Future<void> requestSetMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) async {
    // Legacy calls retain their no-probe behavior. Extended/unknown data must
    // be validated before ANY subset is enqueued (a CV edit writes all three).
    if (data.version >= 8 ||
        data.hasV8Options ||
        data.unknownMidiMappingType != null) {
      _firmwareVersion ??= await requestVersionString();
      data.validateForFirmware(FirmwareVersion(_firmwareVersion ?? ''));
      final observed = await requestMappings(algorithmIndex, parameterNumber);
      if (observed?.packedMappingData.version != 8) {
        throw UnsupportedError('Destination does not report mapping v8');
      }
    }
    final cvMessage = SetCVMappingMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      data: data,
    );
    final midiMessage = SetMidiMappingMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      data: data,
    );
    final i2cMessage = SetI2CMappingMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      data: data,
    );

    final cvPacket = cvMessage.encode();
    final midiPacket = midiMessage.encode();
    final i2cPacket = i2cMessage.encode();

    final key = RequestKey(sysExId: sysExId);

    await Future.wait([
      _scheduler.sendRequest<void>(
        cvPacket,
        key,
        responseExpectation: ResponseExpectation.none,
      ),
      _scheduler.sendRequest<void>(
        midiPacket,
        key,
        responseExpectation: ResponseExpectation.none,
      ),
      _scheduler.sendRequest<void>(
        i2cPacket,
        key,
        responseExpectation: ResponseExpectation.none,
      ),
    ]);
  }

  Future<void> requestSetCVMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) {
    return requestSetMapping(algorithmIndex, parameterNumber, data);
  }

  Future<void> requestSetI2CMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) {
    return requestSetMapping(algorithmIndex, parameterNumber, data);
  }

  Future<void> requestSetMIDIMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) {
    return requestSetMapping(algorithmIndex, parameterNumber, data);
  }

  @override
  Future<RoutingInfo?> requestRoutingInformation(int algorithmIndex) async {
    final message = RequestRoutingInformationMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();

    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respRouting,
      algorithmIndex: algorithmIndex,
    );
    return _scheduler.sendRequest<RoutingInfo>(
      maxRetries: 5,
      timeout: Duration(milliseconds: 500),
      retryDelay: Duration(milliseconds: 50),
      packet,
      key,
      responseExpectation: ResponseExpectation.optional,
    );
  }

  @override
  Future<void> setPerformancePageMapping(
    int slotIndex,
    int parameterNumber,
    int perfPageIndex,
  ) {
    final message = SetPerformancePageMessage(
      sysExId: sysExId,
      slotIndex: slotIndex,
      parameterNumber: parameterNumber,
      perfPageIndex: perfPageIndex,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestRemoteAction(
    RemoteAction action, {
    required DistingRequestCancellation cancellation,
  }) {
    action.validate();
    // Enqueue every chunk synchronously so concurrent actions cannot interleave
    // within one encoder movement. No remote reply or retransmission exists.
    final requests = <Future<void>>[
      for (final command in action.wireActions)
        _scheduler.sendRequest<void>(
          RemoteCommandMessage(sysExId: sysExId, action: command).encode(),
          RequestKey(sysExId: sysExId),
          responseExpectation: ResponseExpectation.none,
          maxRetries: 1,
          cancellation: cancellation,
        ),
    ];
    return Future.wait(requests).then((_) {});
  }

  @override
  Future<void> requestSetAlgorithmVisualStyle(
    int algorithmIndex,
    AlgorithmVisualStyle style,
  ) {
    final message = SetAlgorithmVisualStyleMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      style: style,
    );
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSendSlotName(int algorithmIndex, String name) async {
    final message = SetSlotNameMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      name: name,
    );
    final packet = message.encode();

    final key = RequestKey(sysExId: sysExId);
    return _scheduler.sendRequest<void>(
      maxRetries: 1,
      retryDelay: Duration(milliseconds: 250),
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSetDisplayMode(DisplayMode displayMode) async {
    final message = SetDisplayModeMessage(
      sysExId: sysExId,
      displayMode: displayMode,
    );
    final packet = message.encode();

    final key = RequestKey(sysExId: sysExId);
    return _scheduler.sendRequest<void>(
      maxRetries: 1,
      retryDelay: Duration(milliseconds: 250),
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSetRealTimeClock(int unixTimeSeconds) async {
    final message = SetRealTimeClockMessage(
      sysExId: sysExId,
      unixTimeSeconds: unixTimeSeconds,
    );
    final packet = message.encode();

    final key = RequestKey(sysExId: sysExId);
    return _scheduler.sendRequest<void>(
      maxRetries: 1,
      retryDelay: Duration(milliseconds: 250),
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<ParameterPages?> requestParameterPages(int algorithmIndex) {
    final message = RequestParameterPagesMessage(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
    );
    final packet = message.encode();

    final key = RequestKey(
      sysExId: sysExId,
      algorithmIndex: algorithmIndex,
      messageType: DistingNTRespMessageType.respParameterPages,
    );
    return _scheduler.sendRequest<ParameterPages>(
      maxRetries: 5,
      timeout: Duration(milliseconds: 500),
      retryDelay: Duration(milliseconds: 50),
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<FullPresetDetails?> requestCurrentPresetDetails() async {
    // 1. Fetch preset name and number of slots
    final presetName = await requestPresetName();
    final numSlots = await requestNumAlgorithmsInPreset();

    if (presetName == null || numSlots == null) {
      return null; // Cannot proceed
    }

    // 2. Fetch details for each slot
    final List<FullPresetSlot> fullSlots = [];
    for (int i = 0; i < numSlots; i++) {
      try {
        final slotDetails = await _fetchOnlineSlotDetails(i);
        fullSlots.add(slotDetails);
      } catch (e) {
        return null; // If any slot fails, abort
      }
    }

    // 3. Assemble PresetEntry (always use -1 for ID when fetching from device)
    // The DAO will handle potential updates based on name if necessary (though current DAO doesn't)
    final presetEntry = PresetEntry(
      id: -1, // Use -1 to indicate it's fresh from device, not a DB entry ID
      name: presetName,
      lastModified: DateTime.now(), // Use current time for fetched state
      isTemplate:
          false, // Presets fetched from device are not templates by default
    );

    // 4. Return the complete details
    return FullPresetDetails(preset: presetEntry, slots: fullSlots);
  }

  // Helper method to fetch details for a single slot from the device
  Future<FullPresetSlot> _fetchOnlineSlotDetails(int slotIndex) async {
    // Fetch core info (GUID and Name)
    final algoGuidResult = await requestAlgorithmGuid(slotIndex);
    if (algoGuidResult == null) {
      throw Exception("Failed to get algorithm GUID for slot $slotIndex.");
    }
    final guid = algoGuidResult.guid;
    final String customName =
        algoGuidResult.name; // Device returns custom or default

    // Fetch number of parameters for this specific slot instance
    await requestNumberOfParameters(slotIndex);

    // Fetch Parameter Values
    final paramValuesResult = await requestAllParameterValues(slotIndex);
    final parameterValuesMap = <int, int>{};
    if (paramValuesResult != null) {
      for (final pVal in paramValuesResult.values) {
        parameterValuesMap[pVal.parameterNumber] = pVal.value;
      }
    }

    // Fetch Mappings & String Values (based on actual parameters in this slot)
    final Map<int, PackedMappingData> mappingsMap = {};
    final Map<int, String> parameterStringValuesMap = {};
    for (final pNum in parameterValuesMap.keys) {
      // Mapping
      final mappingResult = await requestMappings(slotIndex, pNum);
      if (mappingResult != null && mappingResult.packedMappingData.isMapped()) {
        mappingsMap[pNum] = mappingResult.packedMappingData;
      }
      // String Value
      final stringValueResult = await requestParameterValueString(
        slotIndex,
        pNum,
      );
      if (stringValueResult?.value != null &&
          stringValueResult!.value.isNotEmpty) {
        parameterStringValuesMap[pNum] = stringValueResult.value;
      }
      // Optional small delay
      await Future.delayed(const Duration(milliseconds: 5));
    }

    // Create PresetSlotEntry
    final presetSlotEntry = PresetSlotEntry(
      id: -1, // Placeholder ID
      presetId: -1, // Placeholder ID
      slotIndex: slotIndex,
      algorithmGuid: guid,
      customName: customName, // Name fetched from device
    );

    // We need an AlgorithmEntry. We only have GUID from device.
    // Ideally, we'd fetch this from a local cache (MetadataDao).
    // For now, create a minimal one. This might break saving if metadata isn't cached.
    // TODO: Inject or access MetadataDao to get the full AlgorithmEntry based on GUID.
    final minimalAlgorithmEntry = AlgorithmEntry(
      guid: guid,
      name: "Unknown (Fetch from DB)", // Placeholder name
      numSpecifications: 0,
    );

    return FullPresetSlot(
      slot: presetSlotEntry,
      // Use minimal entry for now. Needs fixing if DAO requires full entry.
      algorithm: minimalAlgorithmEntry,
      parameterValues: parameterValuesMap,
      parameterStringValues: parameterStringValuesMap,
      mappings: mappingsMap,
    );
  }

  @override
  Future<DirectoryListing?> requestDirectoryListing(String path) =>
      _requestDirectoryListing(path);

  Future<DirectoryListing?> _requestDirectoryListing(
    String path, {
    DistingRequestCancellation? cancellation,
  }) async {
    await _checkSdCardSupport();
    // SD card operations require absolute paths (see installFileToPath
    // in disting_cubit_plugin_delegate.dart for the same normalization).
    final absolutePath = path.startsWith('/') ? path : '/$path';
    final message = RequestDirectoryListingMessage(
      sysExId: sysExId,
      path: absolutePath,
    );
    final packet = message.encode();
    return _sendSdRequest<DirectoryListing>(
      packet,
      SdCardOperation.directoryListing,
      cancellation: cancellation,
    );
  }

  @override
  Future<SdCardStatus?> requestFileDelete(String path) async {
    await _checkSdCardSupport();
    final message = RequestFileDeleteMessage(sysExId: sysExId, path: path);
    final packet = message.encode();
    return _sendSdRequest<SdCardStatus>(packet, SdCardOperation.fileDelete);
  }

  @override
  Future<Uint8List?> requestFileDownload(
    String path, {
    DistingRequestCancellation? cancellation,
  }) async {
    if (cancellation?.isCancelled ?? false) {
      throw const DistingRequestCancelledException();
    }
    fileActivity.requireAvailable(path);
    final absolutePath = path.startsWith('/') ? path : '/$path';
    final packet = RequestFileDownloadMessage(
      sysExId: sysExId,
      path: absolutePath,
    ).encode();
    if (packet.length > 1024) {
      throw const SdCardDownloadException('SD download path is too long.');
    }
    final listing = await _requestDirectoryListing(
      p.posix.dirname(absolutePath),
      cancellation: cancellation,
    );
    if (listing == null) {
      throw const SdCardDownloadException('SD directory listing unavailable.');
    }
    final name = p.posix.basename(absolutePath);
    final entry = listing.entries
        .where((entry) => !entry.isDirectory && entry.name == name)
        .firstOrNull;
    if (entry == null) return null;

    final size = entry.size;
    if (size < 0 || size > SdCardDownloadException.maxFileBytes) {
      throw const SdCardDownloadException(
        'SD download exceeds the supported file size of 50 MiB.',
      );
    }
    final chunk = await _sendSdRequest<FileChunk>(
      packet,
      SdCardOperation.fileDownload,
      preflight: () => fileActivity.requireAvailable(absolutePath),
      cancellation: cancellation,
      downloadBytes: size,
    );
    return chunk?.data;
  }

  @override
  Future<Uint8List?> requestFileDownloadChunk(
    String path,
    int position,
    int count,
  ) async {
    if (position < 0) {
      throw ArgumentError.value(position, 'position', 'must be non-negative');
    }
    if (count < 0) {
      throw ArgumentError.value(count, 'count', 'must be non-negative');
    }
    if (count > 512) {
      throw ArgumentError.value(count, 'count', 'must be 512 bytes or less');
    }
    // The NT protocol has no chunked download operation. Keep this interface
    // method as a local slicing helper so older call sites do not emit invalid
    // offset/count bytes on the wire.
    final bytes = await requestFileDownload(path);
    if (bytes == null) return null;
    final end = position + count;
    if (position > bytes.length || end > bytes.length) return null;
    return Uint8List.fromList(bytes.sublist(position, end));
  }

  @override
  Future<SdCardStatus?> requestFileRename(
    String fromPath,
    String toPath,
  ) async {
    await _checkSdCardSupport();
    final message = RequestFileRenameMessage(
      sysExId: sysExId,
      oldPath: fromPath,
      newPath: toPath,
    );
    final packet = message.encode();
    return _sendSdRequest<SdCardStatus>(packet, SdCardOperation.fileRename);
  }

  @override
  Future<SdCardStatus?> requestFileUpload(String path, Uint8List data) async {
    await _checkSdCardSupport();
    final message = RequestFileUploadMessage(
      sysExId: sysExId,
      path: path,
      fileSize: data.length,
      data: data,
    );
    final packet = message.encode();
    return _sendSdRequest<SdCardStatus>(packet, SdCardOperation.fileUpload);
  }

  @override
  Future<SdCardStatus?> requestFileUploadChunk(
    String path,
    Uint8List data,
    int position, {
    bool createAlways = false,
  }) async {
    await _checkSdCardSupport();
    final message = RequestFileUploadChunkMessage(
      sysExId: sysExId,
      path: path,
      position: position,
      data: data,
      createAlways: createAlways,
    );
    final packet = message.encode();

    return _sendSdRequest<SdCardStatus>(packet, SdCardOperation.fileUpload);
  }

  @override
  Future<SdCardStatus?> requestDirectoryCreate(String path) async {
    await _checkSdCardSupport();
    final message = RequestDirectoryCreateMessage(sysExId: sysExId, path: path);
    final packet = message.encode();
    return _sendSdRequest<SdCardStatus>(
      packet,
      SdCardOperation.directoryCreate,
    );
  }

  @override
  Future<void> requestRescanPlugins({
    DistingRequestCancellation? cancellation,
  }) async {
    if (cancellation?.isCancelled ?? false) {
      throw const DistingRequestCancelledException();
    }
    final version =
        _firmwareVersion ??
        await requestVersionString(cancellation: cancellation);
    if (cancellation?.isCancelled ?? false) {
      throw const DistingRequestCancelledException();
    }
    _firmwareVersion ??= version;
    if (!FirmwareVersion(_firmwareVersion ?? '').hasPluginRescan) {
      throw UnsupportedError('Plug-in rescan requires firmware 1.13 or later.');
    }
    final message = RequestRescanPluginsMessage(sysExId: sysExId);
    final packet = message.encode();
    // The protocol acknowledges rescan too. Discarding its reply would leave
    // an uncorrelatable error able to contaminate the next SD operation.
    await _sendSdRequest<SdCardStatus>(
      packet,
      SdCardOperation.rescanPlugins,
      cancellation: cancellation,
    );
  }

  @override
  Future<void> requestRemountSd() async {
    await _checkSdCardSupport();
    final message = RequestRemountSdMessage(sysExId: sysExId);
    final packet = message.encode();
    await _sendSdRequest<SdCardStatus>(
      packet,
      SdCardOperation.remount,
      responseExpectation: ResponseExpectation.optional,
    );
  }

  @override
  Future<PerformancePageItem?> requestPerfPageItem(int itemIndex) async {
    final message = RequestPerfPageItemMessage(
      sysExId: sysExId,
      itemIndex: itemIndex,
    );
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respPerfPageItem,
      parameterNumber: itemIndex,
    );

    return await _scheduler.sendRequest<PerformancePageItem>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<void> setPerfPageItem(PerformancePageItem item) {
    final message = SetPerfPageItemMessage(sysExId: sysExId, item: item);
    final packet = message.encode();
    final key = RequestKey(sysExId: sysExId);

    return _scheduler.sendRequest<void>(
      packet,
      key,
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestSclFile(String filePath) async {
    final message = RequestSclFileMessage(sysExId: sysExId, filePath: filePath);
    final packet = message.encode();
    await _scheduler.sendRequest<void>(
      packet,
      RequestKey(
        sysExId: sysExId,
        messageType: DistingNTRespMessageType.respMessage,
      ),
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<void> requestKbmFile(String filePath) async {
    final message = RequestKbmFileMessage(sysExId: sysExId, filePath: filePath);
    final packet = message.encode();
    await _scheduler.sendRequest<void>(
      packet,
      RequestKey(
        sysExId: sysExId,
        messageType: DistingNTRespMessageType.respMessage,
      ),
      responseExpectation: ResponseExpectation.none,
    );
  }

  @override
  Future<CpuUsage?> requestCpuUsage() async {
    final message = RequestCpuUsage(sysExId: sysExId);
    final packet = message.encode();
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respCpuUsage,
    );

    return await _scheduler.sendRequest<CpuUsage>(
      packet,
      key,
      responseExpectation: ResponseExpectation.required,
    );
  }

  @override
  Future<MemoryUsage?> requestMemoryUsage(MemoryQueryInput input) {
    final message = RequestMemoryUsageMessage(
      sysExId: sysExId,
      guidBytes: input.guidBytes,
      specificationValues: input.specificationValues,
    );
    final key = RequestKey(
      sysExId: sysExId,
      messageType: DistingNTRespMessageType.respMemoryUsage,
    );

    return _scheduler.sendRequest<MemoryUsage>(
      message.encode(),
      key,
      responseExpectation: ResponseExpectation.required,
      attributionPolicy: ResponseAttributionPolicy.failWhenAmbiguous,
    );
  }

  @override
  Future<void> backupPlugins(
    String backupDirectory, {
    void Function(double progress, String currentFile)? onProgress,
  }) async {
    await _checkSdCardSupport();

    // Plugin directories to backup
    final pluginDirectories = [
      '/programs/lua',
      '/programs/three_pot',
      '/programs/plug-ins',
    ];

    // Collect all files to backup
    final List<String> allFiles = [];

    for (final directory in pluginDirectories) {
      try {
        final listing = await requestDirectoryListing(directory);
        if (listing != null) {
          for (final entry in listing.entries) {
            if (!entry.isDirectory) {
              allFiles.add('$directory/${entry.name}');
            }
          }
        }
      } catch (e) {
        // Directory might not exist, continue with others
      }
    }

    if (allFiles.isEmpty) {
      onProgress?.call(1.0, 'No plugin files found to backup');
      return;
    }

    int processedFiles = 0;

    for (final filePath in allFiles) {
      try {
        onProgress?.call(
          processedFiles / allFiles.length,
          'Downloading $filePath',
        );

        // Download the file
        final fileData = await requestFileDownload(filePath);
        if (fileData != null && fileData.isNotEmpty) {
          // Create local directory structure
          final relativePath = filePath.startsWith('/')
              ? filePath.substring(1)
              : filePath;
          final localFilePath = '$backupDirectory/$relativePath';
          final localFile = File(localFilePath);

          // Ensure directory exists
          await localFile.parent.create(recursive: true);

          // Write file
          await localFile.writeAsBytes(fileData);
        } else {}
      } catch (e) {
        // Continue with other files
      }

      processedFiles++;
      onProgress?.call(
        processedFiles / allFiles.length,
        'Downloaded $filePath',
      );
    }

    onProgress?.call(1.0, 'Backup completed - $processedFiles files backed up');
  }

  // ---------------------------------------------------------------------------
  // Diagnostics
  // ---------------------------------------------------------------------------

  @override
  Map<String, dynamic>? getSchedulerDiagnostics() {
    return _scheduler.getDiagnostics();
  }

  @override
  Map<String, Map<String, dynamic>>? getRttStatsByMessageType() {
    return _scheduler.getRttStatsByMessageType();
  }

  @override
  Map<int, double>? getSlowAlgorithmInfo() {
    return _scheduler.getSlowAlgorithmInfo();
  }
}
