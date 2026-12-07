import CoreMIDI
import FlutterMacOS
import Foundation

func packetList(_ payloads: [(Int, Data)], for device: ConnectedVirtualOrNativeDevice) {
    let size = 80 * 1024
    let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { raw.deallocate() }
    let list = raw.assumingMemoryBound(to: MIDIPacketList.self)
    var packet = MIDIPacketListInit(list)
    for (offset, data) in payloads {
        packet = MIDIPacketListAdd(list, size, packet, UInt64(offset), data.count, [UInt8](data))
    }
    precondition(list.pointee.numPackets == payloads.count)
    device.handlePacketList(UnsafePointer(list), srcConnRefCon: nil)
}

final class CaptureMessenger: NSObject, FlutterBinaryMessenger {
    var last: Data?
    func send(onChannel channel: String, message: Data?) {
        precondition(channel.hasSuffix(".MidiFlutterApi.onDataReceived"))
        last = message
    }
    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {
        send(onChannel: channel, message: message)
        callback?(FlutterStandardMessageCodec.sharedInstance().encode([]))
    }
    func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection { 0 }
    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
let messenger = CaptureMessenger()
let api = MidiFlutterApi(binaryMessenger: messenger)


let stream = StreamHandler()
let a = ConnectedVirtualOrNativeDevice(id: "synthetic", type: "native", streamHandler: stream, client: 0, ports: nil)
let b = ConnectedVirtualOrNativeDevice(id: "second-source", type: "native", streamHandler: stream, client: 0, ports: nil)
var timebase = mach_timebase_info_data_t()
precondition(mach_timebase_info(&timebase) == 0)
let factor = Double(timebase.numer) / Double(timebase.denom)
var events: [(id: String, offset: Int, data: Data, encoded: Data)] = []
stream.onSend = {
    let packet = $0 as! MidiPacket
    let offset = Int(round(Double(packet.timestamp!) / factor))
    api.onDataReceived(packet: packet) { _ in }
    events.append((packet.device!.id!, offset, packet.data!.data, messenger.last!))
}
func flushMainQueue() {
    var drained = false
    DispatchQueue.main.async { drained = true }
    let deadline = Date().addingTimeInterval(5)
    while !drained && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
    precondition(drained)
}
func emit(_ data: [UInt8], at offset: Int, for device: ConnectedVirtualOrNativeDevice) {
    packetList([(offset, Data(data))], for: device)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--self-check" {
    let header: [UInt8] = [0xf0, 0, 0x21, 0x27, 0x6d, 0, 0x7a, 0, 2]
    let stale: [UInt8] = [1, 2, 3, 4]
    let fresh: [UInt8] = [4, 3, 2, 1]
    emit(header + stale.prefix(1), at: 10, for: a)
    packetList([(11, Data([0x90, 0x3c, 0xf8, 0x64])), (12, Data([0x3d, 0x65]))], for: b)
    flushMainQueue()
    precondition(events.filter { $0.id == a.id }.map { [UInt8]($0.data) } == [header + [1]])
    precondition(events.filter { $0.id == b.id }.map { [UInt8]($0.data) } ==
        [[0xf8], [0x90, 0x3c, 0x64], [0x90, 0x3d, 0x65]])

    events.removeAll()
    emit(Array(stale.dropFirst()) + [0xf7], at: 20, for: a) // Already queued.
    a.close()
    emit(header + stale + [0xf7], at: 21, for: a) // Callback during close/reopen.
    flushMainQueue()
    let reopened = ConnectedVirtualOrNativeDevice(
        id: a.id, type: "native", streamHandler: stream, client: 0, ports: nil
    )
    emit(Array(header.prefix(7)), at: 22, for: reopened)
    emit(header + stale + [0xf7], at: 23, for: a) // Old callback after reopen.
    emit(Array(header.dropFirst(7)) + fresh + [0xf8], at: 24, for: reopened)
    emit([0xf7], at: 25, for: reopened)
    emit([0xf0, 0x7d, 1, 0xf0, 0x7d, 2, 0xf7], at: 26, for: b)
    flushMainQueue()
    let received = events.filter { $0.id == reopened.id }.map { [UInt8]($0.data) }
    let ordinary = events.filter { $0.id == b.id }.map { [UInt8]($0.data) }
    guard received == [header + fresh, [0xf8], [0xf7]],
          ordinary == [[0xf0, 0x7d, 1, 0xf7], [0xf0, 0x7d, 2, 0xf7]] else {
        fputs("Native Pigeon boundary: expected only fresh same-ID data and two ordinary frames; received offsets \(events.map { $0.offset })\n", stderr)
        exit(1)
    }
    print("Native Pigeon boundary: queued and late closed-port callbacks dropped; same-ID fresh data, genuine F7, and isolated ordinary MIDI passed")
} else {
    let wire = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let sizes = CommandLine.arguments[2].split(separator: ",").map { Int($0)! }
    var start = 0
    var index = 0
    while start < wire.count {
        let end = min(start + sizes[index % sizes.count], wire.count)
        packetList([(end, wire.subdata(in: start..<end))], for: a)
        start = end
        index += 1
    }
    flushMainQueue()
    var out = Data()
    for event in events {
        precondition(event.id == a.id)
        var pos = UInt32(event.offset).bigEndian
        var len = UInt32(event.encoded.count).bigEndian
        withUnsafeBytes(of: &pos) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(event.encoded)
    }
    FileHandle.standardOutput.write(out)
}
