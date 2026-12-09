// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "deckd",
    platforms: [.macOS(.v14)],
    targets: [
        // 소켓·캡처에 기대지 않는 판단 로직(바인딩 주소 고르기, 송신 대기열 제한).
        // 따로 떼어 `swift test` 로 돌린다.
        .target(
            name: "DeckCore",
            path: "Sources/DeckCore"
        ),
        .executableTarget(
            name: "deckd",
            dependencies: ["DeckCore"],
            path: "Sources/deckd"
        ),
        .testTarget(
            name: "DeckCoreTests",
            dependencies: ["DeckCore"],
            path: "Tests/DeckCoreTests"
        ),
    ]
)
