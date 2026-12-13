#if ENABLE_CARPLAY
import CarPlay
import UIKit

/// CarPlay audio app: Home mixes and Liked songs as list templates, plus the system Now Playing screen.
/// Requires the com.apple.developer.carplay-audio entitlement (paid developer account).
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            let home = CPListTemplate(title: "Home", sections: [])
            home.tabImage = UIImage(systemName: "house.fill")
            let liked = CPListTemplate(title: "Liked", sections: [])
            liked.tabImage = UIImage(systemName: "heart.fill")
            let tabs = CPTabBarTemplate(templates: [home, liked])
            interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
            await load(home: home, liked: liked)
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.interfaceController = nil
    }

    @MainActor
    private func load(home: CPListTemplate, liked: CPListTemplate) async {
        let services = AppServices.shared
        if let response = try? await services.api.home(exploration: services.player.exploration) {
            let items = response.mixes.map { mix -> CPListItem in
                let item = CPListItem(text: mix.title, detailText: mix.subtitle)
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        self?.push(mix.title, tracks: mix.tracks)
                        completion()
                    }
                }
                return item
            }
            home.updateSections([CPListSection(items: items)])
        }
        if let tracks = try? await services.api.library() {
            liked.updateSections([CPListSection(items: trackItems(tracks))])
        }
    }

    @MainActor
    private func trackItems(_ tracks: [Track]) -> [CPListItem] {
        tracks.enumerated().map { index, track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    AppServices.shared.player.play(tracks, startAt: index)
                    self?.interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
                    completion()
                }
            }
            return item
        }
    }

    @MainActor
    private func push(_ title: String, tracks: [Track]) {
        let template = CPListTemplate(title: title, sections: [CPListSection(items: trackItems(tracks))])
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }
}
#endif
