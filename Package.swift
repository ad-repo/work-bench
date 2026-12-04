// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "WorkBench",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WorkBench", targets: ["WorkBench"]),
        .library(name: "MarkdownViewerKit", targets: ["MarkdownViewerKit"]),
        .library(name: "MarkdownViewerChat", targets: ["MarkdownViewerChat"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-markdown.git", from: "0.4.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.3")
    ],
    targets: [
        .target(
            name: "MarkdownViewerKit",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown")
            ]
        ),
        .target(name: "MarkdownViewerChat"),
        .executableTarget(
            name: "WorkBench",
            dependencies: [
                "MarkdownViewerKit",
                "MarkdownViewerChat",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ]
        ),
        .testTarget(
            name: "MarkdownViewerKitTests",
            dependencies: ["MarkdownViewerKit"]
        ),
        .testTarget(
            name: "MarkdownViewerChatTests",
            dependencies: ["MarkdownViewerChat"]
        ),
        .testTarget(
            name: "WorkBenchAppTests",
            dependencies: ["WorkBench"]
        )
    ],
    swiftLanguageModes: [.v5]
)
