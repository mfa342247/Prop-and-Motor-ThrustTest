import SwiftUI
import ThrustBenchCore
import UniformTypeIdentifiers

public struct BenchTabView: View {
    @Bindable public var store: BenchStore

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var cursorSample: ThrustSample?
    @State private var isMetadataSheetPresented = false
    @State private var isExportPresented = false
    @State private var isFileImporterPresented = false
    @State private var importError: String?

    public init(store: BenchStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            Group {
                if verticalSizeClass == .compact {
                    BenchLandscapeContentView(
                        store: store,
                        cursorSample: cursorSample,
                        onCursorSampleChanged: { cursorSample = $0 }
                    )
                } else {
                    BenchPortraitContentView(
                        store: store,
                        cursorSample: cursorSample,
                        onCursorSampleChanged: { cursorSample = $0 }
                    )
                }
            }
            .background(groupedBackgroundColor)
            .navigationTitle("Bench")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        isMetadataSheetPresented = true
                    } label: {
                        Label("Run Info", systemImage: "info.circle")
                    }
                    .frame(minWidth: 44, minHeight: 44)

                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label("Open", systemImage: "folder")
                    }
                    .frame(minWidth: 44, minHeight: 44)

                    Button {
                        isExportPresented = true
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(exportableDocument == nil)
                }
            }
            .sheet(isPresented: $isMetadataSheetPresented) {
                RunInfoSheet(store: store)
            }
            .sheet(isPresented: $isExportPresented) {
                if let doc = exportableDocument {
                    ExportShareSheet(
                        document: doc,
                        comparisonDocument: store.comparisonDocument,
                        timeUnit: store.timeUnit,
                        thrustUnit: store.thrustUnit,
                        domainS: domainPair
                    )
                }
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .json, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .alert("Import Failed", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }

    private var exportableDocument: LoadedGraphDocument? {
        if let active = store.activeDocument, !active.samples.isEmpty {
            return active
        }
        guard !store.displayedSamples.isEmpty else { return nil }
        let meta = RunMetadata(
            name: store.runNameInput.isEmpty ? "Live Thrust Capture" : store.runNameInput,
            motorName: store.motorNameInput,
            propName: store.propNameInput,
            batteryInfo: store.batteryInfoInput
        )
        return LoadedGraphDocument(
            sourceId: "live",
            origin: .live,
            run: meta,
            samples: store.displayedSamples
        )
    }

    private var domainPair: (Double, Double)? {
        guard let s = store.domainStartS, let e = store.domainEndS, e > s else { return nil }
        return (s, e)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                guard let content = String(data: data, encoding: .utf8) else {
                    importError = "File is not valid UTF-8 text."
                    return
                }
                store.openParsedFile(fileName: url.lastPathComponent, content: content)
            } catch {
                importError = error.localizedDescription
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    private var groupedBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color.clear
        #endif
    }
}

public struct BenchPortraitContentView: View {
    @Bindable public var store: BenchStore
    public let cursorSample: ThrustSample?
    public let onCursorSampleChanged: (ThrustSample?) -> Void

    public init(
        store: BenchStore,
        cursorSample: ThrustSample?,
        onCursorSampleChanged: @escaping (ThrustSample?) -> Void
    ) {
        self.store = store
        self.cursorSample = cursorSample
        self.onCursorSampleChanged = onCursorSampleChanged
    }

    public var body: some View {
        VStack(spacing: 8) {
            BenchCompactHeaderBar(store: store)

            TelemetryStripView(
                currentThrustG: cursorSample?.thrustG ?? store.displayedSamples.last?.thrustG,
                isCursorActive: cursorSample != nil,
                stats: store.stats,
                timeUnit: store.timeUnit,
                thrustUnit: store.thrustUnit,
                rateHz: store.chartMode == .review ? nil : primaryDevice?.lastRateHz,
                comparisonName: store.comparisonDocument?.run.name,
                comparisonStats: store.comparisonDocument.map { UnitsAndStats.computeRunStats($0.samples) }
            )

            ThrustCurveChartView(
                samples: store.displayedSamples,
                comparisonDoc: store.comparisonDocument,
                chartMode: store.chartMode,
                timeUnit: store.timeUnit,
                thrustUnit: store.thrustUnit,
                liveWindowSec: store.liveWindowSec,
                domainStartS: store.domainStartS,
                domainEndS: store.domainEndS,
                onDomainChange: { start, end in
                    store.setDomain(startS: start, endS: end)
                },
                onCursorSampleChanged: onCursorSampleChanged
            )
            .frame(minHeight: 160, maxHeight: .infinity)

            BenchActionButtonsRow(store: store, isRigConnected: isRigConnected)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
}

private struct BenchLandscapeContentView: View {
    @Bindable var store: BenchStore
    let cursorSample: ThrustSample?
    let onCursorSampleChanged: (ThrustSample?) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ThrustCurveChartView(
                samples: store.displayedSamples,
                comparisonDoc: store.comparisonDocument,
                chartMode: store.chartMode,
                timeUnit: store.timeUnit,
                thrustUnit: store.thrustUnit,
                liveWindowSec: store.liveWindowSec,
                domainStartS: store.domainStartS,
                domainEndS: store.domainEndS,
                onDomainChange: { start, end in
                    store.setDomain(startS: start, endS: end)
                },
                onCursorSampleChanged: onCursorSampleChanged
            )
            .frame(minHeight: 160, maxHeight: .infinity)

            VStack(spacing: 8) {
                BenchCompactHeaderBar(store: store)

                TelemetryStripView(
                    currentThrustG: cursorSample?.thrustG ?? store.displayedSamples.last?.thrustG,
                    isCursorActive: cursorSample != nil,
                    stats: store.stats,
                    timeUnit: store.timeUnit,
                    thrustUnit: store.thrustUnit,
                    rateHz: store.chartMode == .review ? nil : primaryDevice?.lastRateHz,
                    comparisonName: store.comparisonDocument?.run.name,
                    comparisonStats: store.comparisonDocument.map { UnitsAndStats.computeRunStats($0.samples) }
                )

                Spacer(minLength: 0)

                BenchActionButtonsRow(store: store, isRigConnected: isRigConnected)
            }
            .frame(width: 280)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
}

private struct BenchCompactHeaderBar: View {
    @Bindable var store: BenchStore

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(cardBackgroundColor, in: Capsule())

            Spacer(minLength: 4)

            Menu {
                Section("Thrust Unit") {
                    ForEach(ThrustUnit.allCases) { unit in
                        Button {
                            store.thrustUnit = unit
                        } label: {
                            HStack {
                                Text("\(unit.symbol) · \(unit.label)")
                                if unit == store.thrustUnit {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Section("Time Unit") {
                    ForEach(TimeUnit.allCases) { unit in
                        Button {
                            store.timeUnit = unit
                        } label: {
                            HStack {
                                Text("\(unit.symbol) · \(unit.label)")
                                if unit == store.timeUnit {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("\(store.thrustUnit.symbol) · \(store.timeUnit.symbol)")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 34)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .accessibilityLabel("Units: \(store.thrustUnit.label), \(store.timeUnit.label)")

            if store.chartMode == .review {
                Button {
                    store.selectLive()
                } label: {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 34)
                }
                .buttonStyle(.bordered)
            } else {
                Picker("Live Window", selection: Binding(
                    get: { Int(store.liveWindowSec) },
                    set: { store.liveWindowSec = Double($0) }
                )) {
                    Text("15s").tag(15)
                    Text("30s").tag(30)
                    Text("60s").tag(60)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 136)
                .frame(minHeight: 34)
            }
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

    private var statusTitle: String {
        if store.isRecording {
            return "Recording"
        }
        if store.chartMode == .review {
            return store.activeDocument?.run.name ?? "Review"
        }
        return isRigConnected ? "Connected" : "Offline"
    }

    private var statusDotColor: Color {
        if store.isRecording {
            return .red
        }
        if store.chartMode == .review {
            return .accentColor
        }
        return isRigConnected ? .green : .secondary
    }

    private var cardBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.secondary.opacity(0.1)
        #endif
    }
}

private struct BenchActionButtonsRow: View {
    @Bindable var store: BenchStore
    let isRigConnected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await store.tareDevice() }
            } label: {
                Label("Tare", systemImage: "scalemass")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(!isRigConnected)

            Button {
                Task { await store.toggleRecord() }
            } label: {
                Label(
                    store.isRecording ? "Stop" : "Record",
                    systemImage: store.isRecording ? "stop.fill" : "record.circle"
                )
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(store.isRecording ? .red : .accentColor)
            .disabled(!isRigConnected && !store.isRecording)
        }
    }
}

private struct RunInfoSheet: View {
    @Bindable var store: BenchStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Run Details") {
                    TextField("Run name", text: $store.runNameInput)
                    TextField("Motor", text: $store.motorNameInput)
                    TextField("Propeller", text: $store.propNameInput)
                    TextField("Battery (e.g. 4S 1500mAh)", text: $store.batteryInfoInput)
                }
            }
            .navigationTitle("Run Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
