import PhotosUI
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var glasses: GlassesController
    @State private var urlText = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var busy = false
    @State private var status = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Glasses") {
                    Text("Registration: \(glasses.registration)")
                    Text("Connection: \(glasses.connection)")
                    if let error = glasses.error {
                        Text("Error: \(error)").foregroundStyle(.red)
                    }
                    Text(glasses.message)
                    Button("1. Register with Meta AI") { glasses.register() }
                        .disabled(glasses.isRegistered)
                }
                Section("Play video URL") {
                    TextField("https://…mp4", text: $urlText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Play on glasses") { playURL() }
                        .disabled(busy || urlText.isEmpty)
                }
                Section("Play from Photos") {
                    PhotosPicker("Pick a video", selection: $pickerItem,
                                 matching: .videos)
                        .disabled(busy)
                }
                if busy || !status.isEmpty {
                    Section { Text(status) }
                }
                Section {
                    Button("Stop", role: .destructive) { glasses.stop() }
                }
            }
            .navigationTitle("Display Video Demo")
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { await playPicked(item) }
            }
        }
    }

    private func playURL() {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)) else {
            status = "Invalid URL"
            return
        }
        busy = true
        Task {
            do {
                let relayURL = try await VideoPipeline.prepare(sourceURL: url) {
                    s in Task { @MainActor in status = s }
                }
                status = "Sending to glasses…"
                glasses.play(urlString: relayURL)
            } catch {
                status = "Failed: \(error.localizedDescription)"
            }
            busy = false
        }
    }

    private func playPicked(_ item: PhotosPickerItem) async {
        busy = true
        do {
            status = "Loading from Photos…"
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw VideoPipeline.PipelineError.exportFailed
            }
            let local = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-\(UUID().uuidString).mov")
            try data.write(to: local)
            defer { try? FileManager.default.removeItem(at: local) }
            let relayURL = try await VideoPipeline.prepare(localFile: local) {
                s in Task { @MainActor in status = s }
            }
            status = "Sending to glasses…"
            glasses.play(urlString: relayURL)
        } catch {
            status = "Failed: \(error.localizedDescription)"
        }
        busy = false
        pickerItem = nil
    }
}
