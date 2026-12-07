import SwiftUI
import UIKit

/// Signed out, token rejected, or replacing a token: one paste of the setup text from
/// `serve.py --app-token`, or the two fields typed by hand.
struct SignInView: View {
    enum Mode: Equatable {
        case first
        case rejected(URL)
        case replace(URL)

        var knownURL: URL? {
            switch self {
            case .first: nil
            case .rejected(let u), .replace(let u): u
            }
        }
    }

    let mode: Mode
    var onDone: (() -> Void)?

    @Environment(AppModel.self) private var app
    @State private var urlText = ""
    @State private var tokenText = ""
    @State private var showFields = false
    @State private var checking = false
    @State private var problem: String?
    @FocusState private var focus: Field?

    private enum Field { case url, token }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heading
                VStack(alignment: .leading, spacing: 8) {
                    Text("On the Mac, run")
                        .foregroundStyle(Palette.dim)
                    Text("python3 dashboard/serve.py --app-token")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Palette.ink)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                        .textSelection(.enabled)
                    Text("It copies two lines to the clipboard, the address and the token. With Universal Clipboard they are already on this phone.")
                        .foregroundStyle(Palette.dim)
                }
                .font(.helmBody)

                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in await pasted(text) }
                }
                .buttonBorderShape(.roundedRectangle(radius: 10))
                .tint(Palette.accent)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity)
                .controlSize(.large)
                .disabled(checking)
                .accessibilityHint("Pastes the setup text and checks it with the Mac")
                Text("Paste lights up once the clipboard holds text.")
                    .font(.helmSmall)
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)

                if checking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Checking with the Mac").font(.helmBody).foregroundStyle(Palette.dim)
                    }
                }
                if let problem {
                    Text(problem)
                        .font(.helmBody)
                        .foregroundStyle(Palette.bad)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Problem: \(problem)")
                }

                DisclosureGroup(isExpanded: $showFields) {
                    manualFields.padding(.top, 10)
                } label: {
                    Text("Type the address and token instead")
                        .font(.helmBody)
                        .foregroundStyle(Palette.dim)
                }
                .tint(Palette.faint)

                if case .rejected = mode {
                    Button("Sign out instead") { app.signOut() }
                        .buttonStyle(.helmText)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 48)
            .padding(.bottom, 32)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.bg)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if let url = mode.knownURL, urlText.isEmpty { urlText = url.absoluteString }
            if case .rejected = mode, problem == nil {
                problem = "The Mac refused the app token. Paste the new setup text."
            }
        }
    }

    @ViewBuilder private var heading: some View {
        HStack(spacing: 12) {
            Image("Mark")
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.helmTitle).foregroundStyle(Palette.ink)
                if let url = mode.knownURL {
                    Text(url.host() ?? url.absoluteString).font(.helmSmall).foregroundStyle(Palette.faint).lineLimit(1)
                }
            }
        }
    }

    private var title: String {
        switch mode {
        case .first: "Connect to helm"
        case .rejected: "Token rejected"
        case .replace: "Replace the token"
        }
    }

    private var manualFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("https://your-mac.your-tailnet.example:8643", text: $urlText)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .url)
                .submitLabel(.next)
                .onSubmit { focus = .token }
                .inputBox(focused: focus == .url)
                .accessibilityLabel("Server address")
            // No content type: .password would offer to save the token to iCloud Keychain.
            SecureField("Token", text: $tokenText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .token)
                .submitLabel(.go)
                .onSubmit { Task { await typed() } }
                .inputBox(focused: focus == .token)
                .accessibilityLabel("App token")
            Button("Sign in") { Task { await typed() } }
                .buttonStyle(.helmPrimary)
                .disabled(checking || urlText.trimmingCharacters(in: .whitespaces).isEmpty || tokenText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var allowLoopback: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private func pasted(_ text: String) async {
        // A second paste must not start a check while one runs.
        guard !checking else { return }
        problem = nil
        // Reading changeCount does not ask to paste. If it has not moved once signed in, the
        // clipboard still holds the setup text or token just pasted, so it is cleared.
        let clipboard = UIPasteboard.general.changeCount
        // A lone token goes with the known server or the typed address, checked like line 1.
        switch SetupText.resolve(paste: text, typedURL: urlText, knownURL: mode.knownURL, allowLoopbackHTTP: allowLoopback) {
        case .success(let creds):
            urlText = creds.baseURL.absoluteString
            if await check(creds), UIPasteboard.general.changeCount == clipboard {
                UIPasteboard.general.items = []
            }
        case .failure(let p):
            problem = p.message
        }
    }

    private func typed() async {
        // Return on the token field must not start a second check while one runs.
        guard !checking else { return }
        problem = nil
        switch SetupText.parse(urlText + "\n" + tokenText, allowLoopbackHTTP: allowLoopback) {
        case .success(let creds): await check(creds)
        case .failure(let p): problem = p.message
        }
    }

    /// True once signed in. A sign out or a newer attempt makes this one stale: it says nothing.
    @discardableResult
    private func check(_ creds: Credentials) async -> Bool {
        checking = true
        defer { checking = false }
        if let error = await app.signIn(creds) {
            if error != .cancelled { problem = error.signInMessage }
            return false
        }
        tokenText = ""
        onDone?()
        return true
    }
}

struct SettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var replacing = false
    @State private var confirmSignOut = false

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            List {
                Section("Server") {
                    Text(app.serverURL?.absoluteString ?? "none")
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(Palette.dim)
                        .textSelection(.enabled)
                    Button("Replace token") { replacing = true }
                }
                Section {
                    Toggle("Alert count on the app icon", isOn: $app.badgeOnIcon)
                } footer: {
                    Text("Shows the number of open alerts on the Helm icon while the app runs. iOS asks once for permission.")
                }
                Section {
                    Button("Sign out", role: .destructive) { confirmSignOut = true }
                } footer: {
                    Text("Deletes the address and the token from this phone.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: $replacing) {
                if let url = app.serverURL {
                    SignInView(mode: .replace(url)) { replacing = false }
                }
            }
            .confirmationDialog("Sign out of helm?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { app.signOut() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The address and token are deleted. Paste the setup text again to come back.")
            }
        }
        .tint(Palette.accent)
        .modifier(SignOutErrorAlert(shown: true))
    }
}
