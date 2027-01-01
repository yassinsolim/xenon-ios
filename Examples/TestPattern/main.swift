import Foundation
import XenonIOS
import XenonLauncherUI

// A title needs files. These are only the header of an executable with the title ID of TestPatternPort.mm.
let disc = URL.documentsDirectory.appending(path: "Test Pattern", directoryHint: .isDirectory)
var header = Data(count: 0x80)
for (offset, value) in [(0x00, 0x5845_5832), (0x14, 1), (0x18, 0x0004_0006), (0x1C, 0x40), (0x4C, 0x5450_4154)] as [(Int, UInt32)] {
    withUnsafeBytes(of: value.bigEndian) { header.replaceSubrange(offset..<offset + 4, with: $0) }
}
try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
try header.write(to: disc.appending(path: "default.xex"))
try MainActor.assumeIsolated {
    let library = GameLibrary()
    if library.games.isEmpty {
        try library.add(disc)
    }
}

XenonLauncherApp.main()
