import SwiftUI
import ThrustBenchCore

#if canImport(UIKit)
import UIKit
#endif

public struct ExportShareSheet: View {
    public let document: LoadedGraphDocument
    public let comparisonDocument: LoadedGraphDocument?
    public let timeUnit: TimeUnit
    public let thrustUnit: ThrustUnit
    public let domainS: (Double, Double)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var shareItem: SharePayload?
    @State private var exportError: String?

    private struct SharePayload: Identifiable {
        let id = UUID()
        let url: URL
    }

    public init(
        document: LoadedGraphDocument,
        comparisonDocument: LoadedGraphDocument? = nil,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        domainS: (Double, Double)? = nil
    ) {
        self.document = document
        self.comparisonDocument = comparisonDocument
        self.timeUnit = timeUnit
        self.thrustUnit = thrustUnit
        self.domainS = domainS
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ExportFormat.allCases) { format in
                        Button {
                            export(format: format)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: iconName(for: format))
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(format.label)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(format.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text(".\(format.fileExtension)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(document.run.name)
                } footer: {
                    Text("\(document.samples.count) samples")
                        .monospacedDigit()
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Export Curve")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            #if canImport(UIKit)
            .sheet(item: $shareItem) { payload in
                ActivityShareController(activityItems: [payload.url])
                    .ignoresSafeArea()
            }
            #endif
            .alert("Export Failed", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
        }
    }

    private func iconName(for format: ExportFormat) -> String {
        switch format {
        case .csv: "tablecells"
        case .thrustJson: "curlybraces"
        case .raspEng: "flame"
        case .svg: "scribble.variable"
        case .png: "photo"
        }
    }

    private func export(format: ExportFormat) {
        do {
            let safeBase = sanitizedFileName(document.run.name)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(safeBase).\(format.fileExtension)")

            switch format {
            case .csv:
                let csv = GraphFormats.exportCsv(doc: document)
                try csv.write(to: url, atomically: true, encoding: .utf8)
            case .thrustJson:
                let json = try GraphFormats.exportThrustJson(
                    doc: document,
                    timeUnit: timeUnit,
                    thrustUnit: thrustUnit
                )
                try json.write(to: url, atomically: true, encoding: .utf8)
            case .raspEng:
                let eng = GraphFormats.exportRaspEng(doc: document)
                try eng.write(to: url, atomically: true, encoding: .utf8)
            case .svg:
                let svg = GraphFormats.buildChartSvg(
                    doc: document,
                    timeUnit: timeUnit,
                    thrustUnit: thrustUnit,
                    comparisonDoc: comparisonDocument,
                    isDark: colorScheme == .dark,
                    domainS: domainS
                )
                try svg.write(to: url, atomically: true, encoding: .utf8)
            case .png:
                guard let pngData = ChartPngRenderer.renderPngData(
                    doc: document,
                    timeUnit: timeUnit,
                    thrustUnit: thrustUnit,
                    comparisonDoc: comparisonDocument,
                    isDark: colorScheme == .dark,
                    domainS: domainS
                ) else {
                    exportError = "PNG rendering is only supported on iOS and iPadOS."
                    return
                }
                try pngData.write(to: url, options: .atomic)
            }

            shareItem = SharePayload(url: url)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "thrust-run" : collapsed
    }
}

#if canImport(UIKit)
private struct ActivityShareController: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
