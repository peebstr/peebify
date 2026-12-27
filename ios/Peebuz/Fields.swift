import PhotosUI
import SwiftUI

/// A name with its value on the right. Tapping anywhere puts the cursor at the end, where most corrections start.
struct DetailField: View {
    let name: String
    @Binding var text: String
    @State private var selection: TextSelection?
    @FocusState private var isTyping: Bool

    var body: some View {
        LabeledContent(name) {
            TextField(name, text: $text, selection: $selection)
                .multilineTextAlignment(.trailing).autocorrectionDisabled().focused($isTyping)
        }
        .contentShape(.rect)
        .onTapGesture { isTyping = true }
        .onChange(of: isTyping) { selection = isTyping ? TextSelection(insertionPoint: text.endIndex) : nil }
    }
}

/// Picks a cover from your photos.
struct CoverPicker: View {
    @Binding var picture: Data?
    @Binding var isLoading: Bool
    @State private var photo: PhotosPickerItem?
    @State private var loading: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        PhotosPicker("Choose a cover", selection: $photo, matching: .images).tint(.blue)
            .onChange(of: photo) {
                guard let photo else { return }
                // So the same photo can be picked again.
                self.photo = nil
                loading?.cancel()
                (isLoading, problem) = (true, nil)
                loading = Task {
                    let loaded = try? await photo.loadTransferable(type: Data.self)
                    let cover = if let loaded { await UIImage.cover(from: loaded) } else { Data?.none }
                    // Another photo was picked in the meantime.
                    guard !Task.isCancelled else { return }
                    isLoading = false
                    if let cover { picture = cover } else { problem = "This picture couldn't be opened." }
                }
            }
        if let problem { Text(problem).font(.mono(.footnote)).foregroundStyle(.red) }
    }
}
