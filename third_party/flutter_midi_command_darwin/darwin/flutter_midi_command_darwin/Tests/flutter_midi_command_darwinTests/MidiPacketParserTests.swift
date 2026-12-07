import XCTest
@testable import flutter_midi_command_darwin

final class MidiPacketParserTests: XCTestCase {

    /// Collects every message a parser emits from one pass over `input`.
    private func parse(_ input: [UInt8], maxSysExLength: Int = 65536) -> [[UInt8]] {
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser(maxSysExLength: maxSysExLength) { bytes, _ in
            packets.append(bytes)
        }
        parser.parse(data: Data(input), timestamp: 0)
        return packets
    }

    // MARK: - Running status

    func testSplitsARunningStatusNoteOnRunIntoSeparateMessages() {
        // The core of issue #179: an M-VAVE SMK-25 sends the status byte once.
        XCTAssertEqual(
            parse([0x90, 0x3C, 0x64, 0x40, 0x7F, 0x42, 0x50]),
            [[0x90, 0x3C, 0x64], [0x90, 0x40, 0x7F], [0x90, 0x42, 0x50]]
        )
    }

    func testResolvesRunningStatusForTwoByteMessages() {
        XCTAssertEqual(
            parse([0xC0, 0x01, 0x02, 0x03]),
            [[0xC0, 0x01], [0xC0, 0x02], [0xC0, 0x03]]
        )
    }

    func testRunningStatusSurvivesAClockBetweenTwoMessages() {
        // The clock used to be latched into statusByte before its length was checked, so
        // every subsequent running-status note was silently dropped.
        XCTAssertEqual(
            parse([0x90, 0x3C, 0x64, 0xF8, 0x40, 0x7F]),
            [[0x90, 0x3C, 0x64], [0xF8], [0x90, 0x40, 0x7F]]
        )
    }

    func testRunningStatusIsClearedBySystemCommon() {
        XCTAssertEqual(
            parse([0x90, 0x3C, 0x64, 0xF1, 0x25, 0x40, 0x7F]),
            [[0x90, 0x3C, 0x64], [0xF1, 0x25]]
        )
    }

    func testDropsLeadingOrphanDataBytes() {
        XCTAssertEqual(parse([0x40, 0x7F, 0x90, 0x3C, 0x64]), [[0x90, 0x3C, 0x64]])
    }

    // MARK: - System Real-Time

    func testRealtimeIsEmittedBetweenAStatusByteAndItsData() {
        XCTAssertEqual(parse([0x90, 0xF8, 0x3C, 0x64]), [[0xF8], [0x90, 0x3C, 0x64]])
    }

    func testRealtimeIsEmittedBetweenTwoDataBytes() {
        // The clock used to be appended as data and become the velocity.
        XCTAssertEqual(parse([0x90, 0x3C, 0xFE, 0x64]), [[0xFE], [0x90, 0x3C, 0x64]])
    }

    func testParsesRealtimeSingleByteMessages() {
        XCTAssertEqual(parse([0xF8]), [[0xF8]])
    }

    func testUndefinedRealtimeBytesAreSwallowedButDisturbNothing() {
        XCTAssertEqual(
            parse([0x90, 0x3C, 0xF9, 0x64, 0xFD, 0x40, 0x7F]),
            [[0x90, 0x3C, 0x64], [0x90, 0x40, 0x7F]]
        )
    }

    // MARK: - System Common

    func testSongPositionPointerCarriesTwoDataBytes() {
        XCTAssertEqual(parse([0xF2, 0x01, 0x02]), [[0xF2, 0x01, 0x02]])
    }

    func testSongSelectCarriesOneDataByte() {
        XCTAssertEqual(parse([0xF3, 0x05]), [[0xF3, 0x05]])
    }

    func testTuneRequestIsASingleByte() {
        XCTAssertEqual(parse([0xF6]), [[0xF6]])
    }

    func testUndefinedSystemCommonEmitsNothingAndClearsRunningStatus() {
        XCTAssertEqual(parse([0x90, 0x3C, 0x64, 0xF4, 0x40, 0x7F]), [[0x90, 0x3C, 0x64]])
    }

    func testAStrayEndOfExclusiveEmitsNothingAndClearsRunningStatus() {
        XCTAssertEqual(parse([0x90, 0x3C, 0x64, 0xF7, 0x40, 0x7F]), [[0x90, 0x3C, 0x64]])
    }

    // MARK: - SysEx

    func testSysExPassesARealtimeByteThroughIntact() {
        XCTAssertEqual(
            parse([0xF0, 0x01, 0xF8, 0x02, 0xF7]),
            [[0xF8], [0xF0, 0x01, 0x02, 0xF7]]
        )
    }

    func testSysExIsAbortedByAChannelStatusByteWhichIsThenRedispatched() {
        XCTAssertEqual(
            parse([0xF0, 0x01, 0x02, 0x90, 0x3C, 0x64]),
            [[0xF0, 0x01, 0x02, 0xF7], [0x90, 0x3C, 0x64]]
        )
    }

    func testSecondSysExStartRepairsTheFirstOrdinaryFrame() {
        XCTAssertEqual(
            parse([0xF0, 0x01, 0x02, 0xF0, 0x03, 0xF7]),
            [[0xF0, 0x01, 0x02, 0xF7], [0xF0, 0x03, 0xF7]]
        )
    }

    func testSysExClearsRunningStatus() {
        XCTAssertEqual(
            parse([0x90, 0x3C, 0x64, 0xF0, 0x01, 0xF7, 0x40, 0x7F]),
            [[0x90, 0x3C, 0x64], [0xF0, 0x01, 0xF7]]
        )
    }

    func testSysExIsCappedAndTheStreamRecovers() {
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser(maxSysExLength: 64) { bytes, _ in
            packets.append(bytes)
        }

        parser.parse(data: Data([0xF0] + [UInt8](repeating: 0x01, count: 70_000)), timestamp: 0)
        parser.parse(data: Data([0x90, 0x3C, 0x64]), timestamp: 0)

        XCTAssertEqual(packets, [[0xF0] + [UInt8](repeating: 0x01, count: 62) + [0xF7], [0x90, 0x3C, 0x64]])
    }

    func testDownloadFragmentsAreBoundedAndEndOnlyAtTheRealTerminator() {
        let header: [UInt8] = [0xF0, 0, 0x21, 0x27, 0x6D, 0, 0x7A, 0, 2]
        let payload = [UInt8](repeating: 0x09, count: 76_842)
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser { bytes, _ in packets.append(bytes) }
        parser.parse(data: Data(header.prefix(3)), timestamp: 0)
        XCTAssertTrue(packets.isEmpty)

        parser.parse(data: Data(header.dropFirst(3)) + Data(payload), timestamp: 1)
        XCTAssertEqual(Array(packets.joined()), header + payload)
        XCTAssertTrue(packets.allSatisfy { $0.count <= 4096 })

        parser.parse(data: Data([0xF7]), timestamp: 2)
        XCTAssertEqual(packets.last, [0xF7])
    }

    func testDownloadAbortDoesNotAddATerminatorOrReusePartialData() {
        let header: [UInt8] = [0xF0, 0, 0x21, 0x27, 0x6D, 0, 0x7A, 0, 2]
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser { bytes, _ in packets.append(bytes) }
        parser.parse(data: Data(header + [1, 0xF8, 2]), timestamp: 0)
        parser.parse(data: Data(header + [3, 4, 0xF7]), timestamp: 1)
        XCTAssertEqual(packets, [header + [1], [0xF8], [2], header + [3, 4, 0xF7]])
    }

    func testInterruptedAmbiguousSdHeadersNeverGainATerminator() {
        let header: [UInt8] = [0xF0, 0, 0x21, 0x27, 0x6D, 17, 0x7A]
        for partial in [header, header + [0], header + [1, 0x41]] {
            var packets: [[UInt8]] = []
            let parser = MidiPacketParser { bytes, _ in packets.append(bytes) }
            parser.parse(data: Data(partial.prefix(5)), timestamp: 0)
            parser.parse(data: Data(partial.dropFirst(5) + [0xF8]), timestamp: 1)
            parser.parse(data: Data([0xF0, 0x7D, 2, 0xF7]), timestamp: 2)
            XCTAssertEqual(packets, [[0xF8], [0xF0, 0x7D, 2, 0xF7]])
        }
    }

    func testInterruptedShortOrdinaryFramesRetainLegacyRepair() {
        XCTAssertEqual(
            parse([0xF0, 0xF0, 0x00, 0x21, 0x90, 0x3C, 0x64]),
            [[0xF0, 0xF7], [0xF0, 0x00, 0x21, 0xF7], [0x90, 0x3C, 0x64]]
        )
    }

    func testInterruptedNonDownloadSdSuccessUsesOrdinaryRecovery() {
        let listing: [UInt8] = [0xF0, 0, 0x21, 0x27, 0x6D, 17, 0x7A, 0, 1]
        XCTAssertEqual(
            parse(listing + [0xF0, 0x7D, 0xF7]),
            [listing + [0xF7], [0xF0, 0x7D, 0xF7]]
        )
    }

    // MARK: - State across calls

    func testAMessageSplitAcrossTwoParseCallsEmitsOnce() {
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser { bytes, _ in packets.append(bytes) }

        parser.parse(data: Data([0x90, 0x3C]), timestamp: 0)
        XCTAssertTrue(packets.isEmpty)

        parser.parse(data: Data([0x64]), timestamp: 0)
        XCTAssertEqual(packets, [[0x90, 0x3C, 0x64]])
    }

    func testResetMidMessageEmitsNothing() {
        var packets: [[UInt8]] = []
        let parser = MidiPacketParser { bytes, _ in packets.append(bytes) }

        parser.parse(data: Data([0x90, 0x3C]), timestamp: 0)
        parser.reset()
        parser.parse(data: Data([0x64]), timestamp: 0)

        XCTAssertTrue(packets.isEmpty)
    }

    func testStampsMessagesWithTheTimestampOfTheCompletingCall() {
        var timestamps: [UInt64] = []
        let parser = MidiPacketParser { _, timestamp in timestamps.append(timestamp) }

        parser.parse(data: Data([0x90, 0x3C]), timestamp: 10)
        parser.parse(data: Data([0x64, 0x40, 0x7F]), timestamp: 20)

        XCTAssertEqual(timestamps, [20, 20])
    }
}
