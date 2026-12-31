import SwiftUI
import ThrustBenchCore
import UniformTypeIdentifiers

public struct BenchTabView: View {
    @Bindable public var store: BenchStore

    @State private var cursorSample: ThrustSample?
    @State private var isMetadataExpanded = false
    @State private var isExportPresented = false
    @State private var isFileImporterPresented = false
    @State private var importError: String?

    public init(store: BenchStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusHeaderRow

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

                    controlsRow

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
                        onCursorSampleChanged: { sample in
                            cursorSample = sample
                        }
                    )
                    .frame(height: 290)

                    actionButtonsRow

                    metadataDisclosure
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(groupedBackgroundColor)
            .navigationTitle("Bench")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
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

    private var statusHeaderRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(cardBackgroundColor, in: Capsule())

            if let tared = primaryDevice?.tared, store.chartMode != .review {
                Text(tared ? "Tared" : "Untared")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tared ? Color.green : Color.orange)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(cardBackgroundColor, in: Capsule())
            }

            Spacer()

            if store.chartMode == .review {
                Button {
                    store.selectLive()
                } label: {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
            Menu {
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
            } label: {
                HStack(spacing: 4) {
                    Text(store.thrustUnit.symbol)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("Thrust unit: \(store.thrustUnit.label)")

            Menu {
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
            } label: {
                HStack(spacing: 4) {
                    Text(store.timeUnit.symbol)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("Time unit: \(store.timeUnit.label)")

            Spacer()

            if store.chartMode != .review {
                Picker("Live Window", selection: Binding(
                    get: { Int(store.liveWindowSec) },
                    set: { store.liveWindowSec = Double($0) }
                )) {
                    Text("15s").tag(15)
                    Text("30s").tag(30)
                    Text("60s").tag(60)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
                .frame(minHeight: 44)
            }
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 12) {
            Button {
                Task { await store.tareDevice() }
            } label: {
                Label("Tare", systemImage: "scalemass")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.bordered)
            .disabled(!isBackendConnected)

            Button {
                Task { await store.toggleRecord() }
            } label: {
                Label(
                    store.isRecording ? "Stop" : "Record",
                    systemImage: store.isRecording ? "stop.fill" : "record.circle"
                )
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .tint(store.isRecording ? .red : .accentColor)
            .disabled(!isBackendConnected && !store.isRecording)
        }
    }

    private var metadataDisclosure: some View {
        DisclosureGroup("Run Metadata", isExpanded: $isMetadataExpanded) {
            VStack(spacing: 10) {
                TextField("Run name", text: $store.runNameInput)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 10) {
                    TextField("Motor", text: $store.motorNameInput)
                        .textFieldStyle(.roundedBorder)

                    TextField("Propeller", text: $store.propNameInput)
                        .textFieldStyle(.roundedBorder)
                }

                TextField("Battery (e.g. 4S 1500mAh)", text: $store.batteryInfoInput)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.top, 8)
        }
        .padding(14)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    private var statusTitle: String {
        if store.isRecording {
            return "Recording"
        }
        if store.chartMode == .review {
            return store.activeDocument?.run.name ?? "Review"
        }
        return isBackendConnected ? "Connected" : "Offline"
    }

    private var statusDotColor: Color {
        if store.isRecording {
            return .red
        }
        if store.chartMode == .review {
            return .accentColor
        }
        return isBackendConnected ? .green : .secondary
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

    private var cardBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.secondary.opacity(0.1)
        #endif
    }
}
