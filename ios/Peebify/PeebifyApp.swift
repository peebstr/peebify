import AppIntents
import SwiftUI

@main
struct PeebifyApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var soulseek: Soulseek
    @State private var router = Router()
    @Environment(\.scenePhase) private var phase

    init() {
        Style.apply()
        Storage.clearTemporary()
        Storage.stopCaching()
        let library = Library()
        _library = State(initialValue: library)
        let player = Player(library: library)
        _player = State(initialValue: player)
        let soulseek = Soulseek(library: library)
        soulseek.keeper = DownloadKeeper()
        _soulseek = State(initialValue: soulseek)
        AppDependencyManager.shared.add(dependency: SpokenRequest(library: library, player: player))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(player)
                .environment(soulseek)
                .environment(router)
                .preferredColorScheme(.dark)
                .tint(.white)
                .font(.mono(.body))
        }
        .onChange(of: phase, initial: true) {
            if phase == .active {
                Task {
                    await library.refresh()
                    await soulseek.updateShares()
                }
                soulseek.connect()
            }
        }
    }
}

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @State private var showsPlayer = false
    @State private var keepsTabs = false
    @Namespace private var space

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.place) {
            Tab("Home", systemImage: "house", value: .home) { HomeView() }
            Tab("Library", systemImage: "square.stack", value: .library) { LibraryView() }
            Tab("Soulseek", systemImage: "point.3.connected.trianglepath.dotted", value: .soulseek) { SoulseekView() }
            Tab("Search", systemImage: "magnifyingglass", value: .search, role: .search) { SearchView() }
        }
        .environment(\.isCovered, showsPlayer)
        .tabBarMinimizeBehavior(keepsTabs ? .never : .onScrollDown)
        // Shrunk by the last page, the tabs would stay that way on a page too short to scroll.
        .task(id: [router.home.count, router.library.count, router.search.count]) {
            keepsTabs = true
            try? await Task.sleep(for: .milliseconds(600))
            keepsTabs = false
        }
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer { showsPlayer = true }.matchedTransitionSource(id: "player", in: space)
        }
        .toasts(inset: player.current == nil ? 72 : 128, isCovered: showsPlayer)
        .fullScreenCover(isPresented: $showsPlayer) {
            PlayerView().navigationTransition(.zoom(sourceID: "player", in: space))
        }
        .alert(
            notice?.title ?? "", isPresented: Binding { notice != nil } set: { if !$0 { library.notice = nil; library.downloads.failure = nil } }, presenting: notice
        ) { _ in } message: { if !$0.text.isEmpty { Text($0.text) } }
        .alert(
            "Download on mobile data?", isPresented: Binding { library.downloads.asking != nil } set: { if !$0 { library.downloads.asking = nil } },
            presenting: library.downloads.asking
        ) { asked in
            Button("Download now") { library.downloads.answer(.allowed, for: asked) }
            Button("Wait for Wi-Fi") { library.downloads.answer(.refused, for: asked) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Peebify remembers your answer. You can change it in Settings.") }
    }

    private var notice: Notice? { library.notice ?? library.downloads.failure }
}
