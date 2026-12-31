import Foundation

/// Plain-English copy and defaults for the Rig settings screen.
public enum RigSettingsCopy {
    public static let defaultBoardWifiUrl = "ws://192.168.4.1:81/ws/device"

    public static func modeExplanation(for mode: ConnectionMode) -> String {
        switch mode {
        case .standalone:
            "Connect your iPhone straight to the test board over Wi-Fi. No computer needed."
        case .remoteBackend:
            "Connect through a Mac or PC running the Thrust Bench server on the same network."
        }
    }

    // Primary option: Board's Wi-Fi (ThrustBench-Rig)
    public static let boardWifiTitle = "Board's Wi-Fi (Recommended)"
    public static let boardWifiSteps: [String] = [
        "1. Open iPhone Settings > Wi-Fi and join \"ThrustBench-Rig\".",
        "2. Return here and tap Connect to Board.",
    ]

    // Secondary option: Home Wi-Fi or Personal Hotspot
    public static let wifiReceiverTitle = "Home Wi-Fi or Personal Hotspot"
    public static let wifiReceiverSubtitle = "Let your iPhone listen on your current Wi-Fi or Personal Hotspot so the board can send readings to it."
    public static let wifiReceiverAddressHelp = "Tap an address below to copy it into your board's Wi-Fi setup."

    // Advanced address disclosure
    public static let advancedBoardTitle = "Advanced address"
    public static let advancedBoardExplanation = "Only change this if your board uses a custom network address."

    // Via Computer mode
    public static let computerConnectionTitle = "Computer Address"
    public static let computerConnectionExplanation = "Enter the address shown by the Thrust Bench app on your Mac or PC."
    public static let computerUsbTitle = "USB Cable on Computer"
    public static let computerUsbExplanation = "Pick the USB port your test board is plugged into on that computer."

    // Scale Calibration
    public static let calibrationTitle = "Scale Calibration"
    public static let calibrationStep1 = "Step 1: Make sure the scale is empty, then tap Zero Scale."
    public static let calibrationStep2 = "Step 2: Place a known weight on the scale, enter its grams, and tap Calibrate."

    // Saved Scales
    public static let profilesExplanation = "Save calibration settings for different load cells so you can switch quickly."

    // Practice Mode
    public static let practiceModeTitle = "Practice Mode (No Hardware Needed)"
    public static let practiceModeExplanation = "Generate sample thrust runs on your iPhone to try recording, charts, and exports."
}
