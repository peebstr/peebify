import AppIntents
import SwiftUI

@main
struct PeebuzApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var soulseek: Soulseek
    @Environment(\.scenePhase) private var phase

    init() {
        Style.apply()
        let library = Library()
        _library = State(initialValue: library)
        let player = Player(library: library)
        _player = State(initialValue: player)
        _soulseek = State(initialValue: Soulseek(library: library))
        AppDependencyManager.shared.add(dependency: SpokenRequest(library: library, player: player))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(player)
                .environment(soulseek)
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
    @State private var showsPlayer = false
    @Namespace private var space

    var body: some View {
        @Bindable var library = library
        TabView {
            Tab("Library", systemImage: "square.stack") { LibraryView() }
            Tab("Soulseek", systemImage: "point.3.connected.trianglepath.dotted") { SoulseekView() }
            Tab("Search", systemImage: "magnifyingglass", role: .search) { SearchView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer { showsPlayer = true }.matchedTransitionSource(id: "player", in: space)
        }
        .fullScreenCover(isPresented: $showsPlayer) {
            PlayerView().navigationTransition(.zoom(sourceID: "player", in: space))
        }
        .alert("Peebuz", isPresented: Binding { notice != nil } set: { if !$0 { library.message = nil; library.downloads.failure = nil } }) {
        } message: { Text(notice ?? "") }
    }

    private var notice: String? { library.message ?? library.downloads.failure }
}
