// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pauta",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        // Modelos y persistencia, sin nada de UI: lo usa la app de macOS hoy
        // y lo compartirán el widget y la app de iOS el día que existan.
        .target(
            name: "PautaCore",
            path: "Sources/PautaCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Pauta",
            dependencies: ["PautaCore"],
            path: "Sources/Pauta",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Pauta para Claude: las herramientas y el protocolo MCP, aparte del
        // ejecutable para poder probarlos sin lanzar ningún proceso.
        .target(
            name: "PautaMCP",
            dependencies: ["PautaCore"],
            path: "Sources/PautaMCP",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "pauta-mcp",
            dependencies: ["PautaCore", "PautaMCP"],
            path: "Sources/pauta-mcp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PautaMCPTests",
            dependencies: ["PautaCore", "PautaMCP"],
            path: "Tests/PautaMCPTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PautaCoreTests",
            dependencies: ["PautaCore"],
            path: "Tests/PautaCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
