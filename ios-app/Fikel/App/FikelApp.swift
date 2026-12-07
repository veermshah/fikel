import SwiftData
import SwiftUI

@main
struct FikelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var services = AppServices.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services.api)
                .environment(services.player)
                .environment(services.downloads)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await services.telemetry.flushPending() }
        }
        .modelContainer(services.container)
    }
}

/// Shared singletons so the SwiftUI scene and the (optional) CarPlay scene drive the same player.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let container: ModelContainer
    let api: APIClient
    let telemetry: TelemetryService
    let downloads: DownloadManager
    let player: PlayerService

    private init() {
        do {
            container = try ModelContainer(for: DownloadedTrack.self, PendingEvent.self)
        } catch {
            fatalError("Could not create the SwiftData container: \(error)")
        }
        api = APIClient()
        telemetry = TelemetryService(api: api, context: container.mainContext)
        downloads = DownloadManager(api: api, context: container.mainContext)
        player = PlayerService(api: api, telemetry: telemetry, downloads: downloads)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    #if ENABLE_CARPLAY
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .carTemplateApplication {
            configuration.delegateClass = CarPlaySceneDelegate.self
        }
        return configuration
    }
    #endif
}
