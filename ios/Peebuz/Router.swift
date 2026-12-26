import SwiftUI

/// Which tab is open, and how far into it you are.
@MainActor @Observable
final class Router {
    enum Place: Hashable { case home, library, soulseek, search }

    var place = Place.home
    var home = NavigationPath()
    var library = NavigationPath()
    var search = NavigationPath()

    /// Opens an album or artist in the current tab. Soulseek has none, so the library takes over.
    func open(_ value: some Hashable) {
        switch place {
        case .home: home.append(value)
        case .search: search.append(value)
        case .library: library.append(value)
        case .soulseek:
            place = .library
            library.append(value)
        }
    }
}

enum Shelf: Hashable { case favorites, history }

extension View {
    func libraryDestinations() -> some View {
        navigationDestination(for: Album.self) { AlbumView(shown: $0) }
            .navigationDestination(for: Mix.self) { MixView(mix: $0) }
            .navigationDestination(for: UUID.self) { PlaylistView(id: $0) }
            .navigationDestination(for: String.self) { ArtistView(name: $0) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
            .navigationDestination(for: Shelf.self) { shelf in
                switch shelf {
                case .favorites: FavoritesView()
                case .history: HistoryList().navigationTitle("History").navigationBarTitleDisplayMode(.inline)
                }
            }
    }
}
