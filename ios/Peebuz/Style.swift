import SwiftUI

extension Font {
    enum Face: String { case regular = "JetBrainsMono-Regular", medium = "JetBrainsMono-Medium", bold = "JetBrainsMono-Bold" }

    static func mono(_ style: TextStyle, _ face: Face = .regular) -> Font {
        let size: CGFloat = switch style {
        case .largeTitle: 30
        case .title: 25
        case .title2: 19
        case .title3: 16
        case .subheadline: 14
        case .footnote: 13
        case .caption, .caption2: 12
        default: 15
        }
        return .custom(face.rawValue, size: size, relativeTo: style)
    }
}

extension View {
    func frosted(_ shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

extension View {
    /// A list on the black background, with rows that look like the rest of the app.
    func songList() -> some View { listStyle(.plain).scrollContentBackground(.hidden).listSectionSpacing(0).environment(\.defaultMinListHeaderHeight, 0) }

    /// Beside an index of letters, the rows need more room on the right.
    func plainRow(besideIndex: Bool = false) -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(.init(top: 7, leading: 16, bottom: 7, trailing: besideIndex ? 28 : 16))
    }
}

extension View {
    /// The title of a page in a tab. With a header that already says it, the title waits until you scroll past.
    func pageTitle(_ title: String, belowHeader: Bool = false) -> some View { modifier(PageTitle(title: title, belowHeader: belowHeader)) }
}

private struct PageTitle: ViewModifier {
    @State private var isPast = false
    let title: String
    let belowHeader: Bool

    func body(content: Content) -> some View {
        content.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            // iOS draws the title of these pages in its own font.
            .toolbar {
                ToolbarItem(placement: .principal) {
                    let isShown = isPast || !belowHeader
                    Text(title).font(.mono(.body, .bold)).lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .opacity(isShown ? 1 : 0).accessibilityHidden(!isShown).animation(.easeInOut(duration: 0.2), value: isShown)
                }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 290 } action: { isPast = $1 }
    }
}

/// An icon you can tap anywhere in its 44 points. A frame around a plain button doesn't make it any bigger to the finger.
struct IconButtonStyle: ButtonStyle {
    var maxWidth: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, maxWidth: maxWidth, minHeight: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Like plain, but it leaves dimming to the row. Plain would dim songs that can't play a second time.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.6 : 1) }
}

/// At the largest text sizes a long title would wrap below its icon.
struct RoomyLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        if typeSize.isAccessibilitySize { configuration.title } else { Label(configuration) }
    }
}

extension View {
    func sectionTitle() -> some View { font(.mono(.title2, .bold)).accessibilityAddTraits(.isHeader) }

    /// One line, or two at the largest text sizes, where one would show only a word.
    func nameLines() -> some View { modifier(NameLines()) }
}

private struct NameLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View { content.lineLimit(typeSize.isAccessibilitySize ? 2 : 1) }
}

/// Short facts side by side, or below each other when the text is too large for that.
struct Facts<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        if typeSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 4) { content } } else { HStack(spacing: 8) { content } }
    }
}

/// Makes a plain text button as tall as a finger needs. A frame around the button itself wouldn't.
struct TappableLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration).frame(minHeight: 44).contentShape(.rect) }
}

extension ButtonStyle where Self == RowButtonStyle {
    static var row: Self { .init() }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var icon: Self { .init() }
    static var wideIcon: Self { .init(maxWidth: .infinity) }
}

enum Style {
    /// The song that's playing, and things that are on.
    static let accent = Color(red: 0.77, green: 0.71, blue: 1)
    /// For thin icons, which look darker than text.
    static let brightAccent = Color(red: 0.84, green: 0.76, blue: 1)

    @MainActor static func apply() {
        func font(_ face: Font.Face, _ size: CGFloat) -> UIFont { UIFont(name: face.rawValue, size: size) ?? .systemFont(ofSize: size) }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: font(.bold, 30)]
        UINavigationBar.appearance().titleTextAttributes = [.font: font(.bold, 15)]
        let tabs = UITabBarAppearance()
        tabs.configureWithTransparentBackground()
        for state in [tabs.stackedLayoutAppearance.normal, tabs.stackedLayoutAppearance.selected] {
            state.titleTextAttributes = [.font: font(.medium, 10)]
        }
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs
        UISegmentedControl.appearance().setTitleTextAttributes([.font: font(.medium, 13)], for: .normal)
        UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).defaultTextAttributes = [
            .font: font(.regular, 15), .foregroundColor: UIColor.label,
        ]
    }
}
