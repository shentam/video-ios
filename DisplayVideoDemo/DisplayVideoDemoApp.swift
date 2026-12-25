import MWDATCore
import SwiftUI

@main
struct DisplayVideoDemoApp: App {
    @StateObject private var glasses = GlassesController()

    init() {
        do { try Wearables.configure() }
        catch { assertionFailure("Wearables configure failed: \(error)") }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(glasses)
                .onAppear { glasses.observeRegistration() }
                .onOpenURL { url in
                    guard let components = URLComponents(
                        url: url, resolvingAgainstBaseURL: false),
                          components.queryItems?.contains(
                              where: { $0.name == "metaWearablesAction" }) == true
                    else { return }
                    Task { _ = try? await Wearables.shared.handleUrl(url) }
                }
        }
    }
}
