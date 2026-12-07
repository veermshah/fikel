import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var model = ImportViewModel()
    @State private var pickingFile = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { pickingFile = true } label: {
                        Label("Choose Takeout ZIP or watch-history.json", systemImage: "doc.zipper")
                    }
                } header: {
                    Text("Google Takeout")
                } footer: {
                    Text("At takeout.google.com, select only “YouTube and YouTube Music”, set History format to JSON, and export. Fikel keeps only YouTube Music plays.")
                }

                Section {
                    TextField("https://music.youtube.com/playlist?list=…", text: $model.playlistURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Import playlist") { Task { await model.importPlaylist(api: api) } }
                        .disabled(model.playlistURL.isEmpty || model.isUploading)
                } header: {
                    Text("Public or unlisted playlist")
                }

                if model.isUploading {
                    Section { ProgressView("Uploading…") }
                }
                if let job = model.job {
                    Section("Progress") {
                        LabeledContent("Status", value: job.status.capitalized)
                        if let message = job.message { Text(message).foregroundStyle(.secondary) }
                        if job.total > 0 && job.status == "running" {
                            ProgressView(value: Double(job.processed), total: Double(job.total)) {
                                Text("Enriching metadata in the background")
                            }
                        }
                        if job.finished {
                            Button("Show my mixes") { dismiss() }.bold()
                        }
                    }
                }
                if let error = model.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Import your taste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.zip, .json]) { result in
                if case let .success(url) = result {
                    Task { await model.importFile(url, api: api) }
                }
            }
        }
    }
}
