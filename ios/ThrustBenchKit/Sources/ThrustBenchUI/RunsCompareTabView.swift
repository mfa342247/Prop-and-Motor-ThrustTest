import SwiftUI
import ThrustBenchCore
import UniformTypeIdentifiers

public struct RunsCompareTabView: View {
    @Bindable public var store: BenchStore

    @State private var isFileImporterPresented = false
    @State private var importError: String?

    public init(store: BenchStore) {
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            List {
                if let comparisonDoc = store.comparisonDocument {
                    comparisonDeltaSection(comparisonDoc: comparisonDoc)
                }

                Section {
                    Button {
                        store.selectLive()
                    } label: {
                        HStack {
                            Label("Live Telemetry Stream", systemImage: "dot.radiowaves.left.and.right")
                                .foregroundStyle(.primary)
                            Spacer()
                            if store.selectedSourceId == "live" {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !store.openedFiles.isEmpty {
                    Section("Opened Files") {
                        ForEach(store.openedFiles) { doc in
                            openedFileRow(doc: doc)
                        }
                    }
                }

                Section("Saved Runs") {
                    if store.runs.isEmpty {
                        Text("No saved runs yet. Record a thrust test on the Bench tab or open a curve file.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(store.runs) { run in
                            savedRunRow(run: run)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Runs")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label("Open File", systemImage: "folder.badge.plus")
                    }
                    .frame(minWidth: 44, minHeight: 44)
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

    private func comparisonDeltaSection(comparisonDoc: LoadedGraphDocument) -> some View {
        let compStats = UnitsAndStats.computeRunStats(comparisonDoc.samples)
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Comparing against \(comparisonDoc.run.name)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Clear") {
                        store.compareSourceId = nil
                        store.comparisonDocument = nil
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }

                HStack(spacing: 16) {
                    deltaMetric(
                        title: "Δ Peak",
                        value: formattedThrustDelta(store.stats.peakThrustG - compStats.peakThrustG)
                    )
                    deltaMetric(
                        title: "Δ Mean",
                        value: formattedThrustDelta(store.stats.avgThrustG - compStats.avgThrustG)
                    )
                    deltaMetric(
                        title: "Δ Impulse",
                        value: formattedImpulseDelta(store.stats.totalImpulseNs - compStats.totalImpulseNs)
                    )
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Comparison Summary")
        }
    }

    private func deltaMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
    }

    private func savedRunRow(run: RunMetadata) -> some View {
        let runId = run.id ?? -1
        let sourceKey = "run:\(runId)"
        let isSelected = store.selectedSourceId == sourceKey
        let isCompared = store.compareSourceId == sourceKey

        return Button {
            if let id = run.id {
                Task { await store.selectRun(id: id) }
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(run.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if isCompared {
                            Text("Compare")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                    }

                    let specs = [run.motorName, run.propName, run.batteryInfo]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if !specs.isEmpty {
                        Text(specs.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 10) {
                        Text("Peak \(UnitsAndStats.formatThrust(run.peakThrustG, unit: store.thrustUnit))")
                        Text(UnitsAndStats.formatImpulse(run.totalImpulseNs, unit: store.thrustUnit))
                        Text(UnitsAndStats.formatTime(run.durationS, unit: store.timeUnit))
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if let id = run.id {
                Button {
                    Task { await store.toggleCompareRun(id: id) }
                } label: {
                    Label(isCompared ? "Uncompare" : "Compare", systemImage: "square.on.square.dashed")
                }
                .tint(.accentColor)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let id = run.id {
                Button(role: .destructive) {
                    Task { await store.deleteRun(id: id) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func openedFileRow(doc: LoadedGraphDocument) -> some View {
        let isSelected = store.selectedSourceId == doc.sourceId
        let isCompared = store.compareSourceId == doc.sourceId

        return Button {
            store.selectFile(sourceId: doc.sourceId)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(doc.fileName ?? doc.run.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if isCompared {
                            Text("Compare")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                    }

                    let fileStats = UnitsAndStats.computeRunStats(doc.samples)
                    HStack(spacing: 10) {
                        Text("Peak \(UnitsAndStats.formatThrust(fileStats.peakThrustG, unit: store.thrustUnit))")
                        Text(UnitsAndStats.formatImpulse(fileStats.totalImpulseNs, unit: store.thrustUnit))
                        Text("\(doc.samples.count) pts")
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                store.toggleCompareFile(sourceId: doc.sourceId)
            } label: {
                Label(isCompared ? "Uncompare" : "Compare", systemImage: "square.on.square.dashed")
            }
            .tint(.accentColor)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                store.closeFile(sourceId: doc.sourceId)
            } label: {
                Label("Close", systemImage: "xmark.circle")
            }
        }
    }

    private func formattedThrustDelta(_ deltaG: Double) -> String {
        let sign = deltaG >= 0 ? "+" : "-"
        return "\(sign)\(UnitsAndStats.formatThrust(abs(deltaG), unit: store.thrustUnit))"
    }

    private func formattedImpulseDelta(_ deltaNs: Double) -> String {
        let sign = deltaNs >= 0 ? "+" : "-"
        return "\(sign)\(UnitsAndStats.formatImpulse(abs(deltaNs), unit: store.thrustUnit))"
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
}
