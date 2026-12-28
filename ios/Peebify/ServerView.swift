import SwiftUI

struct ServerView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var isConnecting = false
    @State private var confirmsSignOut = false
    @State private var isChanging = false
    @State private var switching: Server?
    @State private var confirmsSwitch = false
    private enum Field { case address, user, password }
    @FocusState private var typing: Field?

    var body: some View {
        Form {
            if let server = library.server {
                Section {
                    LabeledContent("Status", value: library.isSyncing ? "Checking…" : library.isOnline ? "Online" : "Offline")
                    LabeledContent("Address", value: server.url.absoluteString)
                    LabeledContent("Username", value: server.user)
                    if !library.isOnline, !library.isSyncing { Button("Try again") { Task { await library.refresh(force: true) } }.tint(.blue) }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            if library.server == nil || isChanging { fields }
            if library.server != nil {
                Section {
                    if !isChanging { Button("Change server") { withAnimation { isChanging = true } }.tint(.blue) }
                    Button("Sign out", role: .destructive) { confirmsSignOut = true }
                        .confirmationDialog("Sign out of this server?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { library.signOut(); dismiss() }
                        } message: {
                            Text("Songs on this iPhone stay. \(Self.loss)")
                        }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            address = library.server?.url.absoluteString ?? ""
            user = library.server?.user ?? ""
        }
    }

    private static let loss = "Plays, favorites and playlist changes that haven't reached the server yet are lost."

    @ViewBuilder private var fields: some View {
        Section {
            TextField("https://music.example.com", text: $address).keyboardType(.URL).textContentType(.URL)
                .focused($typing, equals: .address).submitLabel(.next).onSubmit { typing = .user }
            TextField("Username", text: $user).textContentType(.username)
                .focused($typing, equals: .user).submitLabel(.next).onSubmit { typing = .password }
            SecureField("Password", text: $password).textContentType(.password)
                .focused($typing, equals: .password).submitLabel(.go).onSubmit(connect)
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(.red)
            } else if address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") {
                Text("This connection isn't encrypted. Others on the network could see your password.").foregroundStyle(.orange)
            } else if address.contains(".ts.net") {
                Text("Your VPN has to be on for this address.")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .listRowBackground(Color.white.opacity(0.08))
        Section {
            Button(isConnecting ? "Connecting…" : "Connect", action: connect).tint(.blue)
                .disabled(!canConnect)
                .confirmationDialog(
                    isSameUser ? "Is this the same server at a new address?" : "Switch to another account?",
                    isPresented: $confirmsSwitch, titleVisibility: .visible, presenting: switching
                ) { new in
                    if isSameUser { Button("Same server") { signIn(new, isSameServer: true) } }
                    Button(isSameUser ? "Different server" : "Switch", role: .destructive) { signIn(new) }
                } message: { _ in
                    Text(isSameUser ? "The same server keeps your unsent changes, but synced playlists it doesn't have are removed. With a different one, unsent plays, favorites and playlist changes are lost." : Self.loss)
                }
        }
        .listRowBackground(Color.white.opacity(0.08))
    }

    private var isSameUser: Bool { switching?.user == library.server?.user }

    private var canConnect: Bool { !isConnecting && !address.isBlank && !user.isBlank && !password.isEmpty }

    private func connect() {
        guard canConnect else { return }
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), url.host() != nil else {
            problem = "That address isn't valid."
            return
        }
        let new = Server(url: url, user: user, password: password)
        if let old = library.server, new.isOtherAccount(than: old) { (switching, confirmsSwitch) = (new, true) } else { signIn(new) }
    }

    private func signIn(_ new: Server, isSameServer: Bool = false) {
        isConnecting = true
        problem = nil
        Task {
            defer { isConnecting = false }
            do {
                try await library.signIn(new, isSameServer: isSameServer)
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
