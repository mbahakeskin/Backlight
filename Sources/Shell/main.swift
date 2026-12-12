import Foundation
import BacklightKit

// The shell's whole work: load the core the app came with and start it. It does not run again: from then on the core
// that is running loads the next one and hands over to it (Sources/Backlight/Handover.swift).
typealias Start = @convention(c) (NSMutableDictionary?) -> Void

let name = Bundle.main.object(forInfoDictionaryKey: "BacklightCore") as? String ?? "BacklightCore.dylib"
let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/\(name)")
guard let core = dlopen(library.path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(core, "backlight_core_start") else {
    FileHandle.standardError.write(Data("Backlight couldn't load \(library.path): \(dlerror().map { String(cString: $0) } ?? "no entry")\n".utf8))
    exit(1)
}
unsafeBitCast(symbol, to: Start.self)(nil)
