#if os(iOS)
import StoreKit
import StoreKitTest
import XCTest
@testable import Orbit

/// The real purchase code against Apple's own test store, with the products
/// from Orbit.storekit. Nothing is charged.
@MainActor
final class StoreKitFlowTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Orbit/Resources/Orbit.storekit")
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw XCTSkip("The product list can't be read from this device")
        }
        session = try SKTestSession(contentsOf: file)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
    }

    private func purchases(_ what: String, until condition: (PurchaseManager) -> Bool) async -> PurchaseManager {
        let purchases = PurchaseManager()
        await wait(what, purchases, until: condition)
        return purchases
    }

    private func wait(_ what: String, _ purchases: PurchaseManager, until condition: (PurchaseManager) -> Bool) async {
        for _ in 0..<50 {
            await purchases.refreshEntitlements()
            if condition(purchases) { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTFail(what)
    }

    func testLifetimeGivesProUntilItIsRefunded() async throws {
        let transaction = try await session.buyProduct(identifier: PurchaseManager.lifetimeID)
        let purchases = await purchases("Lifetime gave no Pro") { $0.hasLifetime }
        XCTAssertTrue(purchases.isPremium)
        try session.refundTransaction(identifier: UInt(transaction.id))
        await wait("A refund kept Pro", purchases) { !$0.isPremium }
    }

    func testASubscriptionGivesProUntilItExpires() async throws {
        try await session.buyProduct(identifier: PurchaseManager.yearlyID)
        let purchases = await purchases("Yearly gave no Pro") { $0.activeProductID == PurchaseManager.yearlyID }
        try session.expireSubscription(productIdentifier: PurchaseManager.yearlyID)
        await wait("An ended subscription kept Pro", purchases) { !$0.isPremium }
    }
}
#endif
