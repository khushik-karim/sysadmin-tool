// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SysAdminTool",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SysAdminTool",
            path: "Sources/SysAdminTool",
            linkerSettings: [
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Network"),
            ]
        )
    ]
)
