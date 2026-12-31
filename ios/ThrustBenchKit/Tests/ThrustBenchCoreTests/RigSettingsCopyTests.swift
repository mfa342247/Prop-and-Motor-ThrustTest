import Testing
@testable import ThrustBenchCore

@Suite("Rig Settings Plain-English Copy")
struct RigSettingsCopyTests {

    private static let bannedJargon = [
        "FastAPI",
        "non-MFi",
        "CP2102",
        "CH340",
        "UART",
        "Backend",
        "EEPROM",
        "50 Hz",
    ]

    @Test("ConnectionMode uses plain everyday labels")
    func connectionModeLabelsArePlainEnglish() {
        #expect(ConnectionMode.standalone.label == "Direct to Board")
        #expect(ConnectionMode.remoteBackend.label == "Via Computer")
    }

    @Test("Board's Wi-Fi default URL and BenchStore directEspUrl use port 81")
    @MainActor
    func boardWifiDefaultsUsePort81() {
        #expect(RigSettingsCopy.defaultBoardWifiUrl == "ws://192.168.4.1:81/ws/device")
        #expect(BenchStore().directEspUrl == "ws://192.168.4.1:81/ws/device")
    }

    @Test("All RigSettingsCopy strings are non-empty and free of developer jargon")
    func rigSettingsCopyHasNoJargon() {
        let allStrings: [String] = [
            RigSettingsCopy.modeExplanation(for: .standalone),
            RigSettingsCopy.modeExplanation(for: .remoteBackend),
            RigSettingsCopy.boardWifiTitle,
            RigSettingsCopy.wifiReceiverTitle,
            RigSettingsCopy.wifiReceiverSubtitle,
            RigSettingsCopy.wifiReceiverAddressHelp,
            RigSettingsCopy.advancedBoardTitle,
            RigSettingsCopy.advancedBoardExplanation,
            RigSettingsCopy.computerConnectionTitle,
            RigSettingsCopy.computerConnectionExplanation,
            RigSettingsCopy.computerUsbTitle,
            RigSettingsCopy.computerUsbExplanation,
            RigSettingsCopy.calibrationTitle,
            RigSettingsCopy.calibrationStep1,
            RigSettingsCopy.calibrationStep2,
            RigSettingsCopy.profilesExplanation,
            RigSettingsCopy.practiceModeTitle,
            RigSettingsCopy.practiceModeExplanation,
        ] + RigSettingsCopy.boardWifiSteps

        #expect(!RigSettingsCopy.boardWifiSteps.isEmpty)
        for text in allStrings {
            #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            for jargon in Self.bannedJargon {
                #expect(!text.localizedCaseInsensitiveContains(jargon))
            }
        }
    }
}
