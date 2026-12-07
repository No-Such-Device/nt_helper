import Foundation

let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let sizes = CommandLine.arguments[2].split(separator: ",").map { Int($0)! }
let output = FileHandle.standardOutput
let parser = MidiPacketParser { bytes, offset in
    for value in [UInt32(offset), UInt32(bytes.count)] {
        withUnsafeBytes(of: value.bigEndian) { output.write(Data($0)) }
    }
    output.write(Data(bytes))
}

var start = 0
var index = 0
while start < input.count {
    let end = min(start + sizes[index % sizes.count], input.count)
    parser.parse(data: input.subdata(in: start..<end), timestamp: UInt64(end))
    start = end
    index += 1
}
