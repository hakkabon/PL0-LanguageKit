// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "PL0-LanguageKit",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "PL0Language", targets: ["PL0Language"]),
        .library(name: "PL0Execution", targets: ["PL0Execution"]),
        .library(name: "PL0Experiments", targets: ["PL0Experiments"]),
        .executable(name: "pl0-language-server", targets: ["PL0LanguageServerCLI"]),
        .library(name: "PL0Conformance", targets: ["PL0Conformance"]),
        .library(name: "PL0FrontendConformance", targets: ["PL0FrontendConformance"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hakkabon/Grammar.git", .upToNextMinor(from: "0.9.3")),
        .package(url: "https://github.com/hakkabon/Parser.git", .upToNextMinor(from: "0.12.5")),
        .package(url: "https://github.com/hakkabon/Lexer.git", .upToNextMinor(from: "0.12.6")),
        .package(url: "https://github.com/hakkabon/Incremental-Parsing.git", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/hakkabon/Language-Tooling.git", .upToNextMinor(from: "0.10.11")),
        .package(url: "https://github.com/hakkabon/Earley-Parser.git", .upToNextMinor(from: "0.10.10")),
        .package(url: "https://github.com/hakkabon/CYK-Parser.git", .upToNextMinor(from: "0.3.2")),
        .package(url: "https://github.com/hakkabon/RNGLR-Parser.git", .upToNextMinor(from: "0.10.1")),
        .package(url: "https://github.com/hakkabon/LR-Parsing.git", .upToNextMinor(from: "0.8.4")),
        .package(url: "https://github.com/hakkabon/LL-Parsing.git", .upToNextMinor(from: "0.5.5")),
        .package(url: "https://github.com/hakkabon/Earley-TableParser.git", .upToNextMinor(from: "0.3.2")),
        .package(url: "https://github.com/hakkabon/Compiler.git", .upToNextMinor(from: "0.10.2")),
    ],
    targets: [
        .target(name: "PL0Execution", dependencies: ["PL0Language", "CompilerBridge",
            .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
            .product(name: "LanguageTooling", package: "Language-Tooling")]),
        .target(name: "PL0Experiments", dependencies: ["PL0Language",
            .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
            .product(name: "LanguageExperimentProtocol", package: "Language-Tooling"),
            .product(name: "CYK-Parser", package: "CYK-Parser"),
            .product(name: "RNGLR-Parser", package: "RNGLR-Parser"),
            .product(name: "Earley-TableParser", package: "Earley-TableParser"),
            .product(name: "Earley-Parser", package: "Earley-Parser"),
            .product(name: "LR-Parsing", package: "LR-Parsing"),
            .product(name: "LL-Parsing", package: "LL-Parsing"),
            .product(name: "Grammar", package: "Grammar"),
            .product(name: "Parser", package: "Parser"),
        ]),
        .target(
            name: "CompilerBridge",
            dependencies: [
                .product(name: "Compiler", package: "Compiler"),
            ]),
        .target(
            name: "PL0Language",
            dependencies: [
                .product(
                    name: "LanguageExperimentProtocol",
                    package: "Language-Tooling"),
                .product(name: "Grammar", package: "Grammar"),
                .product(name: "Parser", package: "Parser"),
                .product(name: "Lexer", package: "Lexer"),
                .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
                .product(name: "LanguageTooling", package: "Language-Tooling"),
                .product(
                    name: "LanguageToolingFormatting",
                    package: "Language-Tooling"),
                .product(name: "Earley-Parser", package: "Earley-Parser"),
                .product(name: "LR-Parsing", package: "LR-Parsing"),
                .product(name: "LL-Parsing", package: "LL-Parsing"),
            ],
            resources: [.process("Resources")]),
        .executableTarget(name: "PL0LanguageServerCLI", dependencies: ["PL0Language",
            .product(name: "LanguageToolingLSP", package: "Language-Tooling")]),
        .target(name: "PL0Conformance"),
        .target(
            name: "PL0FrontendConformance",
            dependencies: [
                "PL0Language", "PL0Conformance", "PL0Experiments",
                .product(
                    name: "IncrementalParsing",
                    package: "Incremental-Parsing"),
            ]),
        .testTarget(
            name: "PL0LanguageTests",
            dependencies: [
                "PL0Language", "PL0Conformance", "PL0Experiments", "PL0Execution",
                .product(name: "LR-Parsing", package: "LR-Parsing"),
                .product(name: "Grammar", package: "Grammar"),
                .product(name: "Parser", package: "Parser"),
                .product(name: "Earley-Parser", package: "Earley-Parser"),
                .product(name: "LanguageToolingLSP", package: "Language-Tooling"),
                .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
                .product(name: "LanguageTooling", package: "Language-Tooling"),
                .product(
                    name: "LanguageToolingTesting",
                    package: "Language-Tooling"),
                .product(
                    name: "LanguageExperimentProtocol",
                    package: "Language-Tooling"),
            ]),
        .testTarget(
            name: "PL0FrontendConformanceTests",
            dependencies: [
                "PL0FrontendConformance",
                .product(
                    name: "IncrementalParsing",
                    package: "Incremental-Parsing"),
            ]),
    ]
)
