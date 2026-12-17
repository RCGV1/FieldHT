// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FieldHTMac",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "FieldHTMac", targets: ["FieldHTMac"])],
    targets: [
        .target(
            name: "FieldHTProtocol",
            path: "FieldHT",
            exclude: ["Assets.xcassets", "BLE", "Command/CommandConnection.swift", "Data", "Examples", "FieldHTApp.swift",
                      "Info.plist", "PrivacyInfo.xcprivacy", "Intents", "LiveActivity", "RadioController.swift", "Resources",
                      "Satellite", "Services", "SharedUI", "SpeakerMicController.swift", "Support/KeyboardDismissal.swift", "ViewModels", "Views",
                      "Models/RadioControlLayout.swift", "Models/RadioBackup.swift",
                      "Models/RadioState.swift", "Models/BeaconTimingPolicy.swift",
                      "Models/ConnectionUXPolicy.swift", "Models/SatelliteRetunePolicy.swift",
                      "Protocol/RadioMaintenanceCodec.swift", "Protocol/APRSISPasscode.swift",
                      "Protocol/README.md", "Protocol/MessageEncoder.swift", "Command/AsyncSemaphore.swift"],
            sources: ["Models/APRSSymbol.swift", "Models/BeaconSettings.swift", "Models/Channel.swift", "Models/SlotChannelCSV.swift", "Models/DeviceInfo.swift",
                      "Models/PF.swift", "Models/Position.swift", "Models/Settings.swift", "Models/Status.swift",
                      "Models/TncDataFragment.swift", "Models/RadioMaintenance.swift", "Protocol/APRSFrame.swift", "Protocol/KISSReceiver.swift", "Protocol/StartupText.swift", "Protocol/Bitfield.swift",
                      "Protocol/ProtocolConstants.swift", "Protocol/ProtocolDecoder.swift", "Protocol/ProtocolEncoder.swift",
                      "Protocol/ProtocolError.swift", "Command/RadioMessage.swift", "Command/EventMessage.swift", "Support/RadioPresentation.swift"]
        ),
        .target(
            name: "FieldHTAPRSUI",
            dependencies: ["FieldHTProtocol"],
            path: "FieldHT",
            exclude: ["PrivacyInfo.xcprivacy", "BLE", "Command", "Data", "Examples", "FieldHTApp.swift", "Info.plist",
                      "Intents", "LiveActivity", "Models", "Protocol", "RadioController.swift", "Satellite",
                      "Services", "SpeakerMicController.swift", "Support", "ViewModels", "Views"],
            sources: ["SharedUI/RadioArtwork.swift", "SharedUI/APRSSymbolPicker.swift", "SharedUI/StartupTextEditor.swift", "SharedUI/CustomRadioLocationEditor.swift"],
            resources: [.copy("Resources/APRSSymbols"), .copy("Assets.xcassets/UVProOutline.imageset/UVProOutline.svg")]
        ),
        .target(
            name: "RadioSBC",
            path: "ThirdParty/SBC",
            exclude: ["Android.bp", "BUILD.gn", "decoder/Android.bp", "encoder/Android.bp",
                      "decoder/sbcdecoder_fuzzer.c", "decoder/srce/readsamplesjoint.inc", "LICENSE", "NOTICE"],
            sources: ["encoder/srce", "decoder/srce", "FieldHTSBC.c"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("encoder/include"), .headerSearchPath("decoder/include"),
                        .headerSearchPath("compat"), .define("NDEBUG")]
        ),
        .target(name: "FieldHTMacCore", dependencies: ["FieldHTProtocol", "RadioSBC"], path: "macOS/Core"),
        .executableTarget(
            name: "FieldHTMac", dependencies: ["FieldHTProtocol", "FieldHTMacCore", "FieldHTAPRSUI"], path: "macOS/App",
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("AVFoundation")]
        ),
        .testTarget(name: "FieldHTMacCoreTests", dependencies: ["FieldHTProtocol", "FieldHTMacCore"], path: "macOS/Tests"),
        .testTarget(name: "FieldHTMacAudioTests", dependencies: ["FieldHTMac", "FieldHTMacCore"], path: "macOS/AudioTests")
    ],
    swiftLanguageModes: [.v5]
)
