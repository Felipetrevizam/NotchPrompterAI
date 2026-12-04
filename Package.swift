// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotchPrompter",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NotchPrompter", targets: ["NotchPrompter"])
    ],
    dependencies: [
        .package(url: "https://github.com/soffes/HotKey", from: "0.2.1")
    ],
    targets: [
        // Código puro e testável (alinhador de fala, detector de perguntas, parsers de texto).
        .target(
            name: "PrompterCore",
            path: "PrompterCore"
        ),
        .executableTarget(
            name: "NotchPrompter",
            dependencies: ["PrompterCore", "HotKey"],
            path: "notch-prompter",
            exclude: ["Assets.xcassets"]
        ),
        .testTarget(
            name: "PrompterCoreTests",
            dependencies: ["PrompterCore"],
            path: "Tests/PrompterCoreTests"
        )
    ]
)
