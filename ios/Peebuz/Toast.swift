import SwiftUI

/// A short note about what just happened. It goes away by itself.
struct Toast: Identifiable {
    let id = UUID()
    let text: String
    var undo: (() -> Void)?
}

extension View {
    /// On everything that can cover the screen, since a sheet hides the notes below it.
    func toasts(alignment: Alignment = .bottom, inset: CGFloat = 16, isCovered: Bool = false) -> some View {
        modifier(Toasts(alignment: alignment, inset: inset, isCovered: isCovered))
    }
}

private struct Toasts: ViewModifier {
    @Environment(Library.self) private var library
    let alignment: Alignment
    let inset: CGFloat
    /// A sheet that leaves this in view shows them instead.
    let isCovered: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: alignment) {
            Group {
                if isCovered {
                    EmptyView()
                } else if let toast = library.toast {
                    HStack(spacing: 12) {
                        Text(toast.text).lineLimit(2)
                        if let undo = toast.undo {
                            Button { undo(); library.toast = nil } label: {
                                Text("Undo").font(.mono(.footnote, .bold)).foregroundStyle(Style.accent).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .capsule()
                    .id(toast.id)
                } else if let importing = library.importing {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(importing.done < importing.total ? "Importing \(importing.done + 1) of \(importing.total)" : "Reading the songs…").monospacedDigit()
                    }
                    .capsule()
                }
            }
            .padding(alignment == .top ? .top : .bottom, inset)
            .padding(.horizontal, 24)
            .animation(.snappy, value: library.toast?.id)
            .animation(.snappy, value: library.importing == nil)
        }
    }
}

private extension View {
    func capsule() -> some View {
        font(.mono(.footnote)).padding(.horizontal, 18).frame(minHeight: 44)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frosted(.capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
