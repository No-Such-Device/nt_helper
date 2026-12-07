import 'dart:async';

import 'package:nt_helper/models/module_settings.dart';

import 'dart:typed_data';

import 'package:nt_helper/db/daos/presets_dao.dart' show FullPresetDetails;

import 'package:nt_helper/domain/memory_query_input.dart';
import 'package:nt_helper/domain/disting_request_control.dart';
import 'package:nt_helper/models/memory_usage.dart';
import 'package:nt_helper/models/remote_action.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/models/performance_page_item.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/models/cpu_usage.dart';
import 'package:nt_helper/models/sd_card_file_system.dart';
import 'package:nt_helper/models/slot_count_info.dart';

/// Optional extended 0x60 capability implemented by live MIDI managers.
abstract interface class SlotCountInfoProvider {
  Future<SlotCountInfo?> requestSlotCountInfo({
    Duration? timeout,
    int? maxRetries,
  });
}

/// Optional firmware-1.18 capability implemented by live MIDI managers.
abstract interface class AlgorithmVisualStyleWriter {
  Future<void> requestSetAlgorithmVisualStyle(
    int algorithmIndex,
    AlgorithmVisualStyle style,
  );
}

/// Optional live-MIDI capability for respecifying an occupied slot.
abstract interface class AlgorithmRespecificationWriter {
  Future<void> requestRespecifyAlgorithm(
    int algorithmIndex,
    List<int> specifications,
  );
}

/// Optional remote-write capability. Only the live manager implements this;
/// demo and offline managers cannot send hardware gestures.
abstract interface class RemoteControlWriter {
  Future<void> requestRemoteAction(
    RemoteAction action, {
    required DistingRequestCancellation cancellation,
  });
}

/// Optional live settings capability; no offline or demo implementation.
abstract interface class ModuleSettingsTransport {
  Future<ModuleSettingsTree> discoverModuleSettings(
    DistingRequestCancellation cancellation,
  );
  Future<ModuleSettingInfo> requestModuleSettingInfo(
    int id,
    DistingRequestCancellation cancellation,
  );
  Future<ModuleSettingValue> requestModuleSettingValue(
    int id,
    DistingRequestCancellation cancellation,
  );
  Future<ModuleSettingValue> writeModuleSetting(
    int id,
    ModuleSettingValue value,
    DistingRequestCancellation cancellation,
  );
  Future<void> sendModuleSettingsAction(
    int action,
    DistingRequestCancellation cancellation,
  );
}

/// Optional firmware-1.21 capability: the current preset's bus names.
/// Only the live manager implements this; demo and offline have none.
abstract interface class BusNamesReader {
  /// The name of every bus from bus 1, custom or default. Null means no
  /// answer: the firmware does not offer bus names, its version could not be
  /// read, or the reply was missing or unreadable. Null never means the
  /// preset has no custom names.
  Future<List<String>?> requestBusNames();
}

enum BusNameRefusalReason { unsupported, busOutOfRange, invalidName }

/// A bus name write refused before anything was sent to the module.
final class BusNameRefused implements Exception {
  final BusNameRefusalReason reason;
  final String message;

  const BusNameRefused(this.reason, this.message);

  @override
  String toString() => message;
}

/// Optional firmware-1.21 capability: rename one bus of the current preset.
/// Only the live manager implements this; demo and offline have none.
abstract interface class BusNamesWriter {
  /// Sends [name] for [bus] (1-based); a blank name restores the default.
  ///
  /// The module does not reply and tidies the name (it drops trailing
  /// spaces), so read the names back to learn what it stored. Throws
  /// [BusNameRefused], having sent nothing, when the firmware does not offer
  /// bus names, [bus] is not one of the module's buses, or [name] is not at
  /// most 11 printable ASCII characters.
  Future<void> setBusName(int bus, String name);
}

enum UsbMassStorageRefusalReason { unsupported, sdCardBusy, inProgress }

/// USB mass storage mode refused before anything was sent to the module.
final class UsbMassStorageRefused implements Exception {
  final UsbMassStorageRefusalReason reason;
  final String message;

  const UsbMassStorageRefused(this.reason, this.message);

  @override
  String toString() => message;
}

/// Optional firmware-1.21 capability: switch the module to USB mass storage
/// mode. Only the live manager implements this; demo and offline have none.
abstract interface class UsbMassStorageSwitch {
  /// Sends `7F 01` at most once. The module does not reply; its MIDI port
  /// disappears and its SD card mounts on the host until the user leaves the
  /// mode on the module. Throws [UsbMassStorageRefused], having sent nothing,
  /// when the firmware is older than 1.21 or its version cannot be read, the
  /// SD card is in use, or a request is already under way.
  Future<void> requestUsbMassStorage();
}

/// Optional operation-owned catalog requests on the live MIDI transport.
abstract interface class AlgorithmCatalogTransport {
  Future<int?> requestNumberOfAlgorithms({
    DistingRequestCancellation? cancellation,
  });
  Future<AlgorithmInfo?> requestAlgorithmInfo(
    int index, {
    DistingRequestCancellation? cancellation,
  });
  Future<void> requestRescanPlugins({DistingRequestCancellation? cancellation});
}

/// Abstract interface for Disting MIDI communication.
/// Allows for mocking or different implementations.
abstract class IDistingMidiManager {
  // Lifecycle
  void dispose();

  // Requests (returning Futures)
  Future<int?> requestNumberOfAlgorithms();
  Future<AlgorithmInfo?> requestAlgorithmInfo(int index);
  Future<int?> requestNumAlgorithmsInPreset({
    Duration? timeout,
    int? maxRetries,
  });
  Future<String?> requestVersionString();
  Future<String?> requestPresetName();
  Future<List<String>?> requestUnitStrings();
  Future<NumParameters?> requestNumberOfParameters(int algorithmIndex);
  Future<ParameterInfo?> requestParameterInfo(
    int algorithmIndex,
    int parameterNumber,
  );
  Future<ParameterPages?> requestParameterPages(int algorithmIndex);
  Future<AllParameterValues?> requestAllParameterValues(int algorithmIndex);
  Future<ParameterEnumStrings?> requestParameterEnumStrings(
    int algorithmIndex,
    int parameterNumber,
  );
  Future<Mapping?> requestMappings(int algorithmIndex, int parameterNumber);
  Future<RoutingInfo?> requestRoutingInformation(int algorithmIndex);
  Future<ParameterValueString?> requestParameterValueString(
    int algorithmIndex,
    int parameterNumber,
  );
  Future<ParameterValue?> requestParameterValue(
    int algorithmIndex,
    int parameterNumber,
  );
  Future<Algorithm?> requestAlgorithmGuid(
    int algorithmIndex, {
    Duration? timeout,
    int? maxRetries,
    DistingRequestCancellation? cancellation,
    bool rejectAmbiguousResponse = false,
  });
  Future<OutputModeUsage?> requestOutputModeUsage(
    int algorithmIndex,
    int parameterNumber,
  );
  Future<Uint8List?>
  encodeTakeScreenshot(); // Assuming this belongs here, might need adjustment
  Future<CpuUsage?> requestCpuUsage();
  Future<MemoryUsage?> requestMemoryUsage(MemoryQueryInput input);

  // Actions (may return Future<void> or void)
  Future<void> requestWake();
  Future<void> requestReboot();
  Future<void> requestEnterBootloader();
  Future<void> setParameterValue(
    int algorithmIndex,
    int parameterNumber,
    int value,
  );
  Future<void> setParameterString(
    int algorithmIndex,
    int parameterNumber,
    String value,
  );
  Future<void> requestAddAlgorithm(
    AlgorithmInfo algorithm,
    List<int> specifications,
  );
  Future<void> requestRemoveAlgorithm(int algorithmIndex);
  Future<void> requestLoadPlugin(String guid);
  Future<void> requestSetFocus(int algorithmIndex, int parameterNumber);
  Future<void> requestSetPresetName(String newName);
  Future<void> requestSavePreset({int option});
  Future<void> requestMoveAlgorithmUp(int algorithmIndex);
  Future<void> requestMoveAlgorithmDown(int algorithmIndex);
  Future<void> requestNewPreset();
  Future<void> requestLoadPreset(String name, bool append);
  Future<void> requestSetMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  );

  /// Sets the performance page assignment for a parameter.
  ///
  /// - [slotIndex]: Slot index (0-39)
  /// - [parameterNumber]: Parameter number within the algorithm
  /// - [perfPageIndex]: Performance page index (0-30, where 0 = not assigned)
  Future<void> setPerformancePageMapping(
    int slotIndex,
    int parameterNumber,
    int perfPageIndex,
  );
  Future<void> requestSendSlotName(int algorithmIndex, String newName);
  Future<void> requestSetDisplayMode(DisplayMode displayMode);
  Future<void> requestSetRealTimeClock(int unixTimeSeconds);
  Future<FullPresetDetails?> requestCurrentPresetDetails();

  // Lua Operations
  Future<String?> executeLua(String luaScript);
  Future<String?> installLua(int algorithmIndex, String luaScript);

  // SD Card Operations
  Future<DirectoryListing?> requestDirectoryListing(String path);
  Future<Uint8List?> requestFileDownload(
    String path, {
    DistingRequestCancellation? cancellation,
  });

  /// Compatibility helper only.
  ///
  /// The Disting NT SD-card download protocol returns whole files and has no
  /// offset/count request fields. Live implementations must not send invented
  /// chunked download SysEx messages.
  Future<Uint8List?> requestFileDownloadChunk(
    String path,
    int position,
    int count,
  );
  Future<SdCardStatus?> requestFileDelete(String path);
  Future<SdCardStatus?> requestFileRename(String fromPath, String toPath);
  Future<SdCardStatus?> requestFileUpload(String path, Uint8List data);
  Future<SdCardStatus?> requestFileUploadChunk(
    String path,
    Uint8List data,
    int position, {
    bool createAlways = false,
  });
  Future<SdCardStatus?> requestDirectoryCreate(String path);
  Future<void> requestRescanPlugins();
  Future<void> requestRemountSd();

  // Performance Page Items (firmware v1.16+)
  Future<PerformancePageItem?> requestPerfPageItem(int itemIndex);
  Future<void> setPerfPageItem(PerformancePageItem item);

  // Scala/Tuning Operations
  Future<void> requestSclFile(String filePath);
  Future<void> requestKbmFile(String filePath);

  // Backup Operations
  Future<void> backupPlugins(
    String backupDirectory, {
    void Function(double progress, String currentFile)? onProgress,
  });

  // CC notification callback (optional - no-op for offline/mock managers)
  void setCcCallback(void Function(int channel, int cc, int value)? callback) {}
  void clearCcCallback() {}

  // Diagnostics (optional - returns null for offline/mock managers)
  /// Returns overall scheduler diagnostics including RTT stats.
  Map<String, dynamic>? getSchedulerDiagnostics() => null;

  /// Returns RTT statistics broken down by message type.
  Map<String, Map<String, dynamic>>? getRttStatsByMessageType() => null;

  /// Returns slow Algorithm Info requests by algorithm index (>50ms).
  Map<int, double>? getSlowAlgorithmInfo() => null;
}

/// Backwards-compatible extended slot-count request.
///
/// Existing manager adapters only need to implement the legacy count method;
/// live managers implementing [SlotCountInfoProvider] expose bus topology too.
extension SlotCountInfoRequest on IDistingMidiManager {
  Future<SlotCountInfo?> requestSlotCountInfo({
    Duration? timeout,
    int? maxRetries,
  }) async {
    final manager = this;
    if (manager is SlotCountInfoProvider) {
      return (manager as SlotCountInfoProvider).requestSlotCountInfo(
        timeout: timeout,
        maxRetries: maxRetries,
      );
    }
    final slotCount = await requestNumAlgorithmsInPreset(
      timeout: timeout,
      maxRetries: maxRetries,
    );
    return slotCount == null ? null : SlotCountInfo(slotCount: slotCount);
  }
}

extension AlgorithmVisualStyleRequest on IDistingMidiManager {
  Future<void> requestSetAlgorithmVisualStyle(
    int algorithmIndex,
    AlgorithmVisualStyle style,
  ) {
    final manager = this;
    if (manager is AlgorithmVisualStyleWriter) {
      return (manager as AlgorithmVisualStyleWriter)
          .requestSetAlgorithmVisualStyle(algorithmIndex, style);
    }
    return Future<void>.error(
      UnsupportedError('Algorithm visual styling requires live MIDI'),
    );
  }
}

/// Exposes respecification without requiring mock and offline managers to
/// implement or simulate a live device mutation.
extension AlgorithmRespecificationRequest on IDistingMidiManager {
  Future<void> requestRespecifyAlgorithm(
    int algorithmIndex,
    List<int> specifications,
  ) {
    final manager = this;
    if (manager is AlgorithmRespecificationWriter) {
      return (manager as AlgorithmRespecificationWriter)
          .requestRespecifyAlgorithm(algorithmIndex, specifications);
    }
    return Future<void>.error(
      UnsupportedError('Algorithm respecification requires live MIDI'),
    );
  }
}

extension BusNamesRequest on IDistingMidiManager {
  Future<List<String>?> requestBusNames() async {
    final manager = this;
    if (manager is BusNamesReader) {
      return (manager as BusNamesReader).requestBusNames();
    }
    return null;
  }
}

extension BusNamesWrite on IDistingMidiManager {
  Future<void> setBusName(int bus, String name) async {
    final manager = this;
    if (manager is BusNamesWriter) {
      return (manager as BusNamesWriter).setBusName(bus, name);
    }
    throw const BusNameRefused(
      BusNameRefusalReason.unsupported,
      'Bus names can only be changed on a connected module.',
    );
  }
}

extension UsbMassStorageRequest on IDistingMidiManager {
  Future<void> requestUsbMassStorage() async {
    final manager = this;
    if (manager is UsbMassStorageSwitch) {
      return (manager as UsbMassStorageSwitch).requestUsbMassStorage();
    }
    throw const UsbMassStorageRefused(
      UsbMassStorageRefusalReason.unsupported,
      'USB mass storage mode needs a connected module.',
    );
  }
}
