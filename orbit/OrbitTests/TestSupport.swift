import Foundation
@testable import Orbit

// Unit tests never use the real network or the real App Store. Everything that
// would is answered here, and a test replaces only the part it is about.

extension DiscoverySources {
    /// A network with nothing on it.
    static var offline: DiscoverySources {
        var sources = DiscoverySources()
        sources.broadcasts = { _ in true }
        sources.services = []
        sources.savedTV = { _ in nil }
        sources.isReachable = { _, _, _ in false }
        sources.isDenied = { false }
        sources.identify = { _ in nil }
        sources.vestelReply = { _ in nil }
        sources.vestelAddress = { _ in nil }
        sources.panasonicAddress = { _ in nil }
        sources.vizioAddress = { _ in nil }
        sources.philipsAddress = { _ in nil }
        sources.triesUnfinishedBrands = false
        sources.diagnose = {
            TVDiagnosticsReport(
                host: $0, openFindings: [], probedPortCount: 0, legacyAndroidTVServices: 0, headline: "Nothing", detail: nil
            )
        }
        return sources
    }
}

extension AppModel {
    static func offline(owned: @escaping @MainActor () async -> [OwnedPurchase] = { [] }) -> AppModel {
        let model = AppModel(purchases: PurchaseManager(owned: owned))
        model.checkAddress = { _, _ in .silent }
        model.identifySaved = { _, _ in nil }
        model.findMoved = { _, _ in nil }
        model.identifyNew = { _ in nil }
        model.wake = { _ in .sent }
        return model
    }
}
