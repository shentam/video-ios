import Foundation
import MWDATCore
import MWDATDisplay

/// DAT session + Display handling, kept in a non-SwiftUI file so the
/// Display DSL names (Text/Button/Image) don't clash with SwiftUI.
@MainActor
final class GlassesController: ObservableObject {
    @Published var registration = "Unknown"
    @Published var isRegistered = false
    @Published var connection = "Disconnected"
    @Published var displayReady = false
    @Published var message = "Register, then play a video."
    @Published var error: String?

    private var session: DeviceSession?
    private var display: Display?
    private var stateToken: Any?
    private var pendingVideoURL: String?

    func observeRegistration() {
        Task {
            for await state in Wearables.shared.registrationStateStream() {
                registration = "\(state)"
                isRegistered = "\(state)".lowercased().contains("registered")
                    && !"\(state)".lowercased().contains("unregistered")
            }
        }
    }

    func register() {
        Task {
            do { try await Wearables.shared.startRegistration() }
            catch { self.error = error.localizedDescription }
        }
    }

    func play(urlString: String) {
        pendingVideoURL = urlString
        if displayReady {
            sendVideo(urlString)
        } else {
            message = "Connecting to glasses…"
            connect()
        }
    }

    func stop() {
        Task {
            display?.onPlaybackEvent = nil
            try? await display?.sendVideoStop()
            showCard(title: "🎬 Video", body: "Stopped")
        }
    }

    private func connect() {
        guard session == nil else { return }
        do {
            let selector = AutoDeviceSelector(
                wearables: Wearables.shared,
                filter: { $0.supportsDisplay() }
            )
            let newSession = try Wearables.shared.createSession(deviceSelector: selector)
            session = newSession
            Task {
                for await state in newSession.stateStream() {
                    connection = "\(state)"
                    if state == .started { attachDisplay() }
                    if state == .stopped {
                        displayReady = false
                        session = nil
                        display = nil
                    }
                }
            }
            try newSession.start()
        } catch {
            self.error = error.localizedDescription
            session = nil
        }
    }

    private func attachDisplay() {
        guard let session, display == nil else { return }
        do {
            let newDisplay = try session.addDisplay()
            display = newDisplay
            stateToken = newDisplay.statePublisher.listen { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    self.displayReady = state == .started
                    if state == .started {
                        self.connection = "Display ready"
                        if let url = self.pendingVideoURL {
                            self.pendingVideoURL = nil
                            self.sendVideo(url)
                        } else {
                            self.showCard(title: "🎬 Video", body: "Ready")
                        }
                    }
                }
            }
            newDisplay.start()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func showCard(title: String, body: String) {
        guard let display else { return }
        Task {
            do {
                try await display.send(
                    FlexBox(direction: .column, spacing: 12) {
                        Text(title, style: .heading)
                        Text(body, style: .body, wrap: true)
                    }.padding(24)
                )
            } catch { self.error = error.localizedDescription }
        }
    }

    private func sendVideo(_ urlString: String) {
        guard let display else { return }
        message = "Playing on glasses…"
        display.onPlaybackEvent = { [weak self] event in
            if event.type == .ended || event.type == .stopped {
                Task { @MainActor in
                    self?.display?.onPlaybackEvent = nil
                    self?.message = "Finished"
                    self?.showCard(title: "🎬 Video", body: "Finished")
                }
            }
        }
        Task {
            do {
                try await display.send(
                    VideoPlayer(
                        provider: .uri(urlString),
                        codec: .mp4,
                        onError: { [weak self] err in
                            Task { @MainActor in
                                self?.error = err.localizedDescription
                                self?.message = "Video failed on glasses"
                            }
                        }
                    )
                )
            } catch {
                self.error = error.localizedDescription
                message = "Send failed"
            }
        }
    }
}
