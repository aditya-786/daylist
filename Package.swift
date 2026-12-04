// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Daylist",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Daylist", targets: ["Daylist"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .target(name: "DaylistCore"),
        .executableTarget(name: "Daylist", dependencies: ["DaylistCore", "Sparkle"],
                          resources: [.copy("Resources/DaylistIcon.png"),
                                      .copy("Resources/daylist_bridge.py"), .copy("Resources/scan_queue.py"),
                                      .copy("Resources/source_paging.py"), .copy("Resources/production_reviews.py"),
                                      .copy("Resources/custom_model.py")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "DaylistCoreTests", dependencies: ["DaylistCore"]),
        .testTarget(name: "DaylistAppTests", dependencies: ["Daylist", "DaylistCore"])
    ],
    swiftLanguageModes: [.v5]
)
