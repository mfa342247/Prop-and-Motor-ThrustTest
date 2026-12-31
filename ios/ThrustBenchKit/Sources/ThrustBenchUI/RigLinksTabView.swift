import SwiftUI
import ThrustBenchCore

#if canImport(UIKit)
import UIKit
#endif

public struct RigLinksTabView: View {
    @Bindable public var store: BenchStore

    @State private var selectedSerialPort: String = ""
    @State private var knownWeightInput: String = "500"
    @State private var profileNameInput: String = ""
    @State private var copiedAddress: String?
    @State private var showAdvancedBoardAddress: Bool = false

    public init(store: BenchStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            Form {
                modeSection

                if store.connectionMode == .standalone {
                    boardWifiSection
                    homeWifiHotspotSection
                } else {
                    computerConnectionSection
                    computerUsbSection
                }

                calibrationSection
                calibrationProfilesSection
                practiceModeSection
            }
            #if os(iOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Rig")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                if selectedSerialPort.isEmpty, let first = store.remoteSerialPorts.first {
                    selectedSerialPort = first.device
                }
            }
        }
    }

    // MARK: - Connection Mode

    private var modeSection: some View {
        Section {
            Picker("Connection Mode", selection: Binding(
                get: { store.connectionMode },
                set: { store.setConnectionMode($0) }
            )) {
                ForEach(ConnectionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
        } header: {
            Text("How to Connect")
        } footer: {
            Text(RigSettingsCopy.modeExplanation(for: store.connectionMode))
        }
    }

    // MARK: - Board's Wi-Fi (Primary)

    private var boardWifiSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(RigSettingsCopy.boardWifiSteps, id: \.self) { step in
                    Text(step)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)

            Button {
                if store.directEspConnected {
                    store.disconnectDirectEspWs()
                } else {
                    store.connectDirectEspWs()
                }
            } label: {
                HStack {
                    Label(
                        store.directEspConnected ? "Disconnect from Board" : "Connect to Board",
                        systemImage: store.directEspConnected ? "wifi.slash" : "wifi"
                    )
                    Spacer()
                    Circle()
                        .fill(store.directEspConnected ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(store.directEspConnected ? .red : .accentColor)

            DisclosureGroup(RigSettingsCopy.advancedBoardTitle, isExpanded: $showAdvancedBoardAddress) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RigSettingsCopy.advancedBoardExplanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        TextField(RigSettingsCopy.defaultBoardWifiUrl, text: $store.directEspUrl)
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .font(.callout.monospaced())
                            .textFieldStyle(.roundedBorder)

                        Button("Reset") {
                            store.directEspUrl = RigSettingsCopy.defaultBoardWifiUrl
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 36)
                        .disabled(store.directEspUrl == RigSettingsCopy.defaultBoardWifiUrl)
                    }
                }
                .padding(.top, 4)
            }
        } header: {
            Text(RigSettingsCopy.boardWifiTitle)
        }
    }

    // MARK: - Home Wi-Fi or Personal Hotspot

    private var homeWifiHotspotSection: some View {
        Section {
            Toggle("Listen on Wi-Fi / Hotspot", isOn: Binding(
                get: { store.hubStatus.running },
                set: { enable in
                    if enable {
                        store.startWifiHub()
                    } else {
                        store.stopWifiHub()
                    }
                }
            ))
            .frame(minHeight: 44)

            if store.hubStatus.running {
                if store.hubStatus.localUrls.isEmpty {
                    Text("Listening on port \(store.hubStatus.port). Join Wi-Fi or turn on Personal Hotspot to see your address.")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(RigSettingsCopy.wifiReceiverAddressHelp)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(store.hubStatus.localUrls, id: \.self) { url in
                        Button {
                            copyToClipboard(url)
                        } label: {
                            HStack {
                                Text(url)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Label(
                                    copiedAddress == url ? "Copied" : "Copy",
                                    systemImage: copiedAddress == url ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                LabeledContent("Connected Boards") {
                    Text("\(store.hubStatus.connectedDeviceCount)")
                        .monospacedDigit()
                }
            }

            if let error = store.hubStatus.lastError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(RigSettingsCopy.wifiReceiverTitle)
        } footer: {
            Text(RigSettingsCopy.wifiReceiverSubtitle)
        }
    }

    // MARK: - Via Computer

    private var computerConnectionSection: some View {
        Section {
            TextField("http://192.168.1.100:8000", text: $store.remoteUrl)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .font(.body.monospaced())

            Button {
                if store.remoteConnected {
                    store.disconnectRemoteBackend()
                } else {
                    Task { await store.connectRemoteBackend() }
                }
            } label: {
                HStack {
                    Text(store.remoteConnected ? "Disconnect Computer" : "Connect to Computer")
                    Spacer()
                    Circle()
                        .fill(store.remoteConnected ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                }
                .frame(minHeight: 44)
            }

            if let error = store.remoteError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(RigSettingsCopy.computerConnectionTitle)
        } footer: {
            Text(RigSettingsCopy.computerConnectionExplanation)
        }
    }

    private var computerUsbSection: some View {
        Section {
            HStack {
                Picker("USB Port", selection: $selectedSerialPort) {
                    if store.remoteSerialPorts.isEmpty {
                        Text("No USB devices found").tag("")
                    } else {
                        ForEach(store.remoteSerialPorts) { port in
                            Text("\(port.device) (\(port.description))").tag(port.device)
                        }
                    }
                }
                .disabled(store.remoteSerialPorts.isEmpty)

                Button {
                    Task { await store.refreshRemoteSerialPorts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh USB ports")
            }

            HStack(spacing: 12) {
                Button("Connect USB") {
                    guard !selectedSerialPort.isEmpty else { return }
                    Task { await store.connectRemoteSerial(port: selectedSerialPort) }
                }
                .disabled(!store.remoteConnected || selectedSerialPort.isEmpty)
                .frame(maxWidth: .infinity, minHeight: 44)

                Button("Disconnect", role: .destructive) {
                    Task { await store.disconnectRemoteSerial() }
                }
                .disabled(!store.remoteConnected || !store.remoteSerialConnected)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        } header: {
            Text(RigSettingsCopy.computerUsbTitle)
        } footer: {
            Text(RigSettingsCopy.computerUsbExplanation)
        }
    }

    // MARK: - Scale Calibration

    private var calibrationSection: some View {
        Section {
            Text(RigSettingsCopy.calibrationStep1)
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                Task { await store.tareDevice() }
            } label: {
                Label("Step 1: Zero Scale", systemImage: "scalemass")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
            }
            .disabled(!isRigConnected)

            Text(RigSettingsCopy.calibrationStep2)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                TextField("Known weight (g)", text: $knownWeightInput)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .monospacedDigit()

                Button("Step 2: Calibrate") {
                    if let grams = Double(knownWeightInput), grams > 0 {
                        Task { await store.calibrateDevice(knownWeightG: grams) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                .disabled(!isRigConnected || (Double(knownWeightInput) ?? 0) <= 0)
            }

            if let device = primaryDevice,
               let offset = device.offset,
               let scale = device.scaleFactor {
                LabeledContent("Current Calibration") {
                    Text("zero \(offset) · factor \(String(format: "%.3f", scale))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(RigSettingsCopy.calibrationTitle)
        }
    }

    // MARK: - Saved Scales

    private var calibrationProfilesSection: some View {
        Section {
            HStack(spacing: 10) {
                TextField("Scale name", text: $profileNameInput)
                Button("Save") {
                    let trimmed = profileNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        await store.saveCalibrationProfile(name: trimmed)
                        profileNameInput = ""
                    }
                }
                .frame(minHeight: 44)
                .disabled(profileNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            ForEach(store.calibrationProfiles) { profile in
                Button {
                    Task { await store.activateCalibrationProfile(id: profile.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name)
                                .foregroundStyle(.primary)
                            Text("zero \(profile.offset) · factor \(String(format: "%.3f", profile.scaleFactor))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if profile.isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Saved Scales")
        } footer: {
            Text(RigSettingsCopy.profilesExplanation)
        }
    }

    // MARK: - Practice Mode

    private var practiceModeSection: some View {
        Section {
            Picker("Test Pattern", selection: Binding(
                get: { store.simulatorStatus.profile },
                set: { newProfile in
                    if store.simulatorStatus.running {
                        Task {
                            await store.startSimulator(
                                profile: newProfile,
                                peakThrustG: store.simulatorStatus.peakThrustG
                            )
                        }
                    } else {
                        store.simulatorStatus.profile = newProfile
                    }
                }
            )) {
                ForEach(SimulatorProfile.allCases) { profile in
                    Text(profile.label).tag(profile)
                }
            }
            .frame(minHeight: 44)

            if store.simulatorStatus.profile == .manualThrottle {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Throttle")
                        Spacer()
                        Text("\(Int((store.simulatorStatus.targetThrottle * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.simulatorStatus.targetThrottle },
                            set: { newVal in
                                Task { await store.setSimulatorThrottle(newVal) }
                            }
                        ),
                        in: 0...1
                    )
                }
                .padding(.vertical, 4)
            }

            Button {
                Task {
                    if store.simulatorStatus.running {
                        await store.stopSimulator()
                    } else {
                        await store.startSimulator(profile: store.simulatorStatus.profile)
                    }
                }
            } label: {
                Label(
                    store.simulatorStatus.running ? "Stop Practice Run" : "Start Practice Run",
                    systemImage: store.simulatorStatus.running ? "stop.fill" : "play.fill"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(store.simulatorStatus.running ? .red : .accentColor)
        } header: {
            Text(RigSettingsCopy.practiceModeTitle)
        } footer: {
            Text(RigSettingsCopy.practiceModeExplanation)
        }
    }

    private var primaryDevice: DeviceState? {
        store.devices.first(where: { $0.connected }) ?? store.devices.first
    }

    private var isRigConnected: Bool {
        if store.connectionMode == .remoteBackend {
            return store.remoteConnected
        }
        return store.hubStatus.running
            || store.directEspConnected
            || store.simulatorStatus.running
            || store.devices.contains(where: { $0.connected })
    }

    private func copyToClipboard(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #endif
        copiedAddress = value
    }
}
