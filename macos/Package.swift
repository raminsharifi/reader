// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PhononReaderMac",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "phonon-reader",
            targets: ["PhononReader"]
        ),
        .library(
            name: "ReaderCore",
            targets: ["ReaderCore"]
        ),
        .library(
            name: "ReaderWorker",
            targets: ["ReaderWorker"]
        ),
        .library(
            name: "ReaderAudio",
            targets: ["ReaderAudio"]
        ),
        .library(
            name: "ReaderState",
            targets: ["ReaderState"]
        ),
        .library(
            name: "ReaderDesign",
            targets: ["ReaderDesign"]
        ),
        .library(
            name: "ReaderText",
            targets: ["ReaderText"]
        ),
        .library(
            name: "ReaderLibraryUI",
            targets: ["ReaderLibraryUI"]
        ),
        .library(
            name: "ReaderNavigationUI",
            targets: ["ReaderNavigationUI"]
        ),
        .library(
            name: "ReaderControlsUI",
            targets: ["ReaderControlsUI"]
        ),
        .library(
            name: "ReaderAppSupport",
            targets: ["ReaderAppSupport"]
        ),
        .library(
            name: "ReaderSidebarUI",
            targets: ["ReaderSidebarUI"]
        ),
        .library(
            name: "ReaderTransportUI",
            targets: ["ReaderTransportUI"]
        ),
        .library(
            name: "ReaderWorkspaceUI",
            targets: ["ReaderWorkspaceUI"]
        ),
        .library(
            name: "ReaderSpeechUI",
            targets: ["ReaderSpeechUI"]
        ),
        .library(
            name: "ReaderShellUI",
            targets: ["ReaderShellUI"]
        ),
    ],
    targets: [
        .target(
            name: "ReaderCore",
            dependencies: []
        ),
        .target(
            name: "ReaderWorker",
            dependencies: ["ReaderCore"]
        ),
        .target(
            name: "ReaderAudio",
            dependencies: ["ReaderCore"]
        ),
        .target(
            name: "ReaderState",
            dependencies: ["ReaderCore"]
        ),
        .target(
            name: "ReaderDesign",
            dependencies: ["ReaderCore"]
        ),
        .target(
            name: "ReaderText",
            dependencies: ["ReaderDesign", "ReaderCore"]
        ),
        .target(
            name: "ReaderLibraryUI",
            dependencies: ["ReaderDesign", "ReaderCore"]
        ),
        .target(
            name: "ReaderNavigationUI",
            dependencies: ["ReaderDesign", "ReaderCore"]
        ),
        .target(
            name: "ReaderControlsUI",
            dependencies: ["ReaderDesign", "ReaderCore"]
        ),
        .target(
            name: "ReaderAppSupport",
            dependencies: ["ReaderCore", "ReaderWorker", "ReaderAudio", "ReaderState"]
        ),
        .target(
            name: "ReaderSidebarUI",
            dependencies: ["ReaderCore", "ReaderDesign", "ReaderLibraryUI", "ReaderNavigationUI", "ReaderState"]
        ),
        .target(
            name: "ReaderTransportUI",
            dependencies: ["ReaderCore", "ReaderDesign", "ReaderControlsUI", "ReaderState"]
        ),
        .target(
            name: "ReaderWorkspaceUI",
            dependencies: ["ReaderCore", "ReaderDesign", "ReaderText", "ReaderState"]
        ),
        .target(
            name: "ReaderSpeechUI",
            dependencies: ["ReaderCore", "ReaderDesign", "ReaderState"]
        ),
        .target(
            name: "ReaderShellUI",
            dependencies: [
                "ReaderCore",
                "ReaderDesign",
                "ReaderState",
                "ReaderAppSupport",
                "ReaderSidebarUI",
                "ReaderNavigationUI",
                "ReaderControlsUI",
                "ReaderTransportUI",
                "ReaderWorkspaceUI",
                "ReaderSpeechUI",
            ]
        ),
        .executableTarget(
            name: "PhononReader",
            dependencies: [
                "ReaderAppSupport",
                "ReaderTransportUI",
                "ReaderShellUI",
            ]
        ),
        .testTarget(
            name: "ReaderCoreTests",
            dependencies: ["ReaderCore"],
            resources: [
                .copy("Fixtures"),
            ]
        ),
        .testTarget(
            name: "ReaderWorkerTests",
            dependencies: ["ReaderWorker", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderAudioTests",
            dependencies: ["ReaderAudio", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderStateTests",
            dependencies: ["ReaderState", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderTextTests",
            dependencies: ["ReaderText", "ReaderDesign", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderLibraryUITests",
            dependencies: ["ReaderLibraryUI", "ReaderDesign", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderNavigationUITests",
            dependencies: ["ReaderNavigationUI", "ReaderDesign", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderControlsUITests",
            dependencies: ["ReaderControlsUI", "ReaderDesign", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderAppSupportTests",
            dependencies: ["ReaderAppSupport", "ReaderWorker", "ReaderAudio", "ReaderState", "ReaderCore"]
        ),
        .testTarget(
            name: "ReaderSidebarUITests",
            dependencies: [
                "ReaderSidebarUI",
                "ReaderLibraryUI",
                "ReaderNavigationUI",
                "ReaderDesign",
                "ReaderState",
                "ReaderWorker",
                "ReaderAudio",
                "ReaderCore",
            ]
        ),
        .testTarget(
            name: "ReaderTransportUITests",
            dependencies: [
                "ReaderTransportUI",
                "ReaderControlsUI",
                "ReaderDesign",
                "ReaderState",
                "ReaderWorker",
                "ReaderAudio",
                "ReaderCore",
            ]
        ),
        .testTarget(
            name: "ReaderWorkspaceUITests",
            dependencies: [
                "ReaderWorkspaceUI",
                "ReaderText",
                "ReaderDesign",
                "ReaderState",
                "ReaderWorker",
                "ReaderAudio",
                "ReaderCore",
            ]
        ),
        .testTarget(
            name: "ReaderSpeechUITests",
            dependencies: [
                "ReaderSpeechUI",
                "ReaderCore",
                "ReaderDesign",
                "ReaderState",
                "ReaderWorker",
                "ReaderAudio",
            ]
        ),
        .testTarget(
            name: "ReaderShellUITests",
            dependencies: [
                "ReaderShellUI",
                "ReaderCore",
                "ReaderWorker",
                "ReaderAudio",
                "ReaderState",
                "ReaderDesign",
                "ReaderText",
                "ReaderLibraryUI",
                "ReaderNavigationUI",
                "ReaderControlsUI",
                "ReaderAppSupport",
                "ReaderSidebarUI",
                "ReaderTransportUI",
                "ReaderWorkspaceUI",
                "ReaderSpeechUI",
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
