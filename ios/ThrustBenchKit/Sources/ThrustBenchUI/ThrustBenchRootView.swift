import SwiftUI
import ThrustBenchCore

public struct ThrustBenchRootView: View {
    @State private var store = BenchStore()

    private enum TabSelection: Hashable {
        case bench
        case runs
        case rig
    }

    @State private var selectedTab: TabSelection = .bench

    public init() {}

    public var body: some View {
        Group {
            if #available(iOS 18.0, macOS 15.0, *) {
                tabContent
                    .tabViewStyle(.sidebarAdaptable)
            } else {
                tabContent
            }
        }
        .tint(Color("AccentColor"))
        .onOpenURL { url in
            store.openFileURL(url)
            selectedTab = .bench
        }
        .alert(
            "Bench Notice",
            isPresented: Binding(
                get: { store.bannerMessage != nil },
                set: { if !$0 { store.clearBanner() } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.clearBanner()
            }
        } message: {
            Text(store.bannerMessage ?? "")
        }
    }

    private var tabContent: some View {
        TabView(selection: $selectedTab) {
            BenchTabView(store: store)
                .tabItem {
                    Label("Bench", systemImage: "chart.xyaxis.line")
                }
                .tag(TabSelection.bench)

            RunsCompareTabView(store: store, onOpenOnBench: {
                selectedTab = .bench
            })
                .tabItem {
                    Label("Runs", systemImage: "square.stack.3d.up.fill")
                }
                .tag(TabSelection.runs)

            RigLinksTabView(store: store)
                .tabItem {
                    Label("Rig", systemImage: "slider.horizontal.3")
                }
                .tag(TabSelection.rig)
        }
    }
}
