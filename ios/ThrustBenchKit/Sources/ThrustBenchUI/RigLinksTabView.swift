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

    public init(store: BenchStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            Form {
                modeSection

                if store.connectionMode == .standalone {
                    standaloneHubSection
                    directEspSection
                } else {
                    remoteBackendSection
                    remoteSerialSection
                }

                calibrationSection
                calibrationProfilesSection
                simulatorSection
            }
            #if os(iOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Rig")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .onAppear {
                if selectedSerialPort.isEmpty, let first = store.remoteSerialPorts.first {
                    selectedSerialPort = first.device
                }
            }
        }
    }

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
            Text("Mode")
        } footer: {
            Text("iOS restricts direct non-MFi USB-UART adapters (CP2102/CH340); connect over Wi-Fi Hub, Direct ESP WebSocket, or a Remote FastAPI host.")
        }
    }

    private var standaloneHubSection: some View {
        Section {
            Toggle("Phone Wi-Fi / Hotspot Hub", isOn: Binding(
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
                    Text("Listening on port \(store.hubStatus.port) (connect Wi-Fi or Personal Hotspot to view IP)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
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

                LabeledContent("Connected Devices") {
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
            Text("Standalone Wi-Fi Hub")
        }
    }

    private var directEspSection: some View {
        Section {
            TextField("ws://192.168.4.1/ws/device", text: $store.directEspUrl)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .font(.body.monospaced())

            Button {
                if store.directEspConnected {
                    store.disconnectDirectEspWs()
                } else {
                    store.connectDirectEspWs()
                }
            } label: {
                Text(store.directEspConnected ? "Disconnect Direct ESP" : "Connect Direct ESP")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(store.directEspConnected ? .red : .accentColor)
        } header: {
            Text("Direct ESP WebSocket")
        }
    }

    private var remoteBackendSection: some View {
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
                    Text(store.remoteConnected ? "Disconnect Backend" : "Connect Backend")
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
            Text("Remote FastAPI Server")
        }
    }

    private var remoteSerialSection: some View {
        Section {
            HStack {
                Picker("Serial Port", selection: $selectedSerialPort) {
                    if store.remoteSerialPorts.isEmpty {
                        Text("No ports found").tag("")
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
                .accessibilityLabel("Refresh serial ports")
            }

            HStack(spacing: 12) {
                Button("Connect Port") {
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
            Text("Remote USB Serial")
        }
    }

    private var calibrationSection: some View {
        Section {
            Button {
                Task { await store.tareDevice() }
            } label: {
                Label("Step 1: Tare Zero Load", systemImage: "scalemass")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
            }
            .disabled(!isBackendConnected)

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
                .disabled(!isBackendConnected || (Double(knownWeightInput) ?? 0) <= 0)
            }

            if let device = primaryDevice,
               let offset = device.offset,
               let scale = device.scaleFactor {
                LabeledContent("Active Factor") {
                    Text("offset \(offset) · scale \(String(format: "%.3f", scale))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Load-Cell Calibration")
        } footer: {
            Text("Firmware caps calibration bursts at 200 samples; default uses 20 samples.")
        }
    }

    private var calibrationProfilesSection: some View {
        Section {
            HStack(spacing: 10) {
                TextField("Profile name", text: $profileNameInput)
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
                            Text("offset \(profile.offset) · scale \(String(format: "%.3f", profile.scaleFactor))")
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
            Text("Calibration Profiles")
        }
    }

    private var simulatorSection: some View {
        Section {
            Picker("Profile", selection: Binding(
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
                        Text("RC Throttle")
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
                    store.simulatorStatus.running ? "Stop 50 Hz Simulator" : "Start 50 Hz Simulator",
                    systemImage: store.simulatorStatus.running ? "stop.fill" : "play.fill"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .tint(store.simulatorStatus.running ? .red : .accentColor)
        } header: {
            Text("Bench Simulator")
        }
    }

    private var primaryDevice: DeviceState? {
        store.devices.first(where: { $0.connected }) ?? store.devices.first
    }

    private var isBackendConnected: Bool {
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
