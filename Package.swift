// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CedarNotes",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // Vendored SQLCipher 4.20.0 amalgamation (see Sources/CSQLCipher/VENDORED.md).
        // SQLCIPHER_CRYPTO_CC uses Apple's CommonCrypto, no third-party crypto.
        .target(
            name: "CSQLCipher",
            path: "Sources/CSQLCipher",
            cSettings: [
                .define("SQLITE_HAS_CODEC"),
                .define("SQLCIPHER_CRYPTO_CC"),
                .define("SQLITE_EXTRA_INIT", to: "sqlcipher_extra_init"),
                .define("SQLITE_EXTRA_SHUTDOWN", to: "sqlcipher_extra_shutdown"),
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_TEMP_STORE", to: "2"),
                // The amalgamation references debug-only struct members and
                // forward functions inside assert(); NDEBUG (always set by the
                // official build) compiles those out.
                .define("NDEBUG"),
                .headerSearchPath("include"),
            ],
            linkerSettings: [
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "CedarNotes",
            dependencies: ["CSQLCipher"],
            path: "Sources/CedarNotes"
        )
    ]
)
