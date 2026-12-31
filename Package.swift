// swift-tools-version:5.10
// Hortator — la boîte à rythmes Hortator (firmware du FM-1) en app macOS native.
import PackageDescription

let package = Package(
    name: "Hortator",
    platforms: [.macOS("12.3")],
    targets: [
        // Le firmware d'origine, compilé tel quel : engine.c inclut ses sources, les autres .c ne se compilent pas seuls.
        .target(
            name: "CHortator", path: "Sources/CHortator", exclude: ["upstream"], sources: ["engine.c", "bridge.c"],
            cSettings: [.headerSearchPath("upstream/gen"), .headerSearchPath("upstream/firmware/src"),
                        .headerSearchPath("upstream/tests"), .unsafeFlags(["-O2", "-w"])]),
        .executableTarget(name: "Hortator", dependencies: ["CHortator"], path: "Sources/Hortator"),
    ]
)
