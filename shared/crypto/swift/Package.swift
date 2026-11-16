// swift-tools-version:5.9
// RavenCrypto: the Swift port of raven's end-to-end encryption, format version 1
// (shared/crypto/SPEC.md). CryptoKit (AES-256-GCM, HKDF-SHA256, SHA-256) plus CommonCrypto
// (PBKDF2-HMAC-SHA256) and Security (SecRandomCopyBytes). No third-party dependencies.
// ravenh (iOS 17) and the raven iOS native plugin (iOS 16.4) adopt it in E4b/E5.
import PackageDescription

let package = Package(
    name: "RavenCrypto",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "RavenCrypto", targets: ["RavenCrypto"]),
    ],
    targets: [
        .target(name: "RavenCrypto"),
        // Cross-language harness (shared/crypto/rust/cross): reads a JSON request on stdin.
        .executableTarget(name: "ravencrypto-cross", dependencies: ["RavenCrypto"]),
        .testTarget(name: "RavenCryptoTests", dependencies: ["RavenCrypto"]),
    ]
)
