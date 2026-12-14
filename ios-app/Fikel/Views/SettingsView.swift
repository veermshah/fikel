import SwiftUI

struct SettingsView: View {
    @Environment(APIClient.self) private var api
    @Environment(DownloadManager.self) private var downloads
    @State private var ping: Ping?
    @State private var status: String?
    @State private var checking = false
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var api = api
        Form {
            Section {
                TextField("http://192.168.1.10:8000", text: $api.serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("API token (optional)", text: $api.token)
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Text("Test connection")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
            } header: {
                Text("Server")
            } footer: {
                Text("Run the Fikel backend with Docker on your computer or home server, then enter its address. Use your Tailscale or LAN IP when you're away from the simulator.")
            }

            if let ping {
                Section("Server status") {
                    LabeledContent("Version", value: ping.version)
                    LabeledContent("CLAP audio AI", value: ping.clap.available ? (ping.clap.device ?? "ready") : "off")
                    LabeledContent("Analyzed tracks", value: "\(ping.indexedTracks)")
                    LabeledContent("Analysis queue", value: "\(ping.analysisQueue)")
                }
            } else if let status {
                Section { Text(status).foregroundStyle(.red) }
            }

            Section("Downloads") {
                LabeledContent("Downloaded songs", value: "\(downloads.downloadedIds.count)")
                LabeledContent("On this device", value: ByteCountFormatter.string(fromByteCount: downloads.bytesUsed, countStyle: .file))
                Button("Remove all downloads", role: .destructive) { confirmingClear = true }
                    .disabled(downloads.downloadedIds.isEmpty && downloads.queue.isEmpty)
            }

            Section("About") {
                LabeledContent("Fikel", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Link("Source on GitHub", destination: URL(string: "https://github.com/veermshah/fikel")!)
            }
        }
        .navigationTitle("Settings")
        .task { await check() }
        .confirmationDialog("Cancel pending downloads and remove all downloaded songs?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { downloads.removeAll() }
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            ping = try await api.ping()
            status = nil
        } catch {
            ping = nil
            status = "Can't reach the server: \(error.localizedDescription)"
        }
    }
}
