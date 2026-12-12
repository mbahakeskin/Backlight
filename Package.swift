// swift-tools-version: 6.2
import PackageDescription

// For editing and type-checking (`swift build`). The app itself is put together by build.sh, which compiles the core
// as a library under a module name of its own each time (see Sources/Kit/include/BacklightKit.h).
let package = Package(
    name: "Backlight",
    platforms: [.macOS("27.0")],
    targets: [
        // Objective-C: the classes that outlive a core, and catching an exception WebKit throws.
        .target(name: "BacklightKit", path: "Sources/Kit"),
        // The shell: loads the core and starts it.
        .executableTarget(name: "Backlight", dependencies: ["BacklightKit"], path: "Sources/Shell"),
        .target(
            name: "BacklightCore",
            dependencies: ["BacklightKit"],
            path: "Sources/Backlight",
            // Everything here is interface code; main-actor by default keeps
            // Swift 6's checking without annotating every type.
            swiftSettings: [.defaultIsolation(MainActor.self)]
        )
    ]
)
