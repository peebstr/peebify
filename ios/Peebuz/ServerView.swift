import SwiftUI

struct ServerView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var isConnecting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://machine.tailnet.ts.net", text: $address).keyboardType(.URL).textContentType(.URL)
                    TextField("Username", text: $user).textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                } footer: {
                    Text(problem ?? "Tailscale has to be on for a ts.net address.").foregroundStyle(problem == nil ? Color.secondary : .red)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Button(isConnecting ? "Connecting…" : "Connect", action: connect).tint(.blue)
                        .disabled(isConnecting || address.isEmpty || user.isEmpty || password.isEmpty)
                    if library.server != nil {
                        Button("Sign out", role: .destructive) { library.signOut(); dismiss() }
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .onAppear {
                address = library.server?.url.absoluteString ?? ""
                user = library.server?.user ?? ""
            }
        }
        .presentationBackground { Style.sheet }
    }

    private func connect() {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), url.host() != nil else {
            problem = "That address isn't valid."
            return
        }
        isConnecting = true
        problem = nil
        Task {
            defer { isConnecting = false }
            do {
                try await library.signIn(Server(url: url, user: user, password: password))
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
