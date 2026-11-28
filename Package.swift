// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "utm-mcp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "utm-mcp", targets: ["utm-mcp"]),
        .executable(name: "utm-mcp-helper", targets: ["utm-mcp-helper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1"),
    ],
    targets: [
        // Talks to UTM. No MCP code here, so it can be tested on its own.
        .target(name: "UTMKit"),
        // The MCP server: tool definitions and the stdio transport.
        .executableTarget(
            name: "utm-mcp",
            dependencies: [
                "UTMKit",
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        // Runs inside macOS guests, for the mouse and controls (see its main.swift).
        .executableTarget(name: "utm-mcp-helper"),
        .testTarget(name: "UTMKitTests", dependencies: ["UTMKit"], resources: [.copy("Fixtures")]),
    ]
)
