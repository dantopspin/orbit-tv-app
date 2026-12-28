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
        // The test store starts on its own time. Buying before it knows the
        // products waits forever, so make sure of it first.
        let ids = PurchaseManager.proProductIDs
        let deadline = Date.now + 30
        while true {
            let known = try await within(10, "Asking the test store for its products") {
                try await Product.products(for: ids).count
            }
            if known == ids.count { return }
            guard .now < deadline else { throw TooSlow(what: "The test store knows \(known) of \(ids.count) products") }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private func buy(_ productID: String) async throws -> UInt64 {
        let session = session!
        return try await within(30, "Buying \(productID)") { try await session.buyProduct(identifier: productID).id }
    }

    /// The test store can take over a minute to answer on GitHub's machines,
    /// also about an end or a refund it was just told of. That is its time, not
    /// Orbit's, so Orbit's own limit starts after it. A question can also be
    /// lost, so it is asked again, as Orbit does.
    private func storeKnows(_ what: String, _ answer: @escaping @Sendable () async -> Bool) async throws {
        try await within(90, what) {
            try await withCheckedThrowingContinuation { continuation in
                let once = Once<Void>(continuation)
                // Apart from each other, so a lost one holds up nothing.
                for wait in stride(from: 0, to: 90, by: 10) {
                    Task {
                        try? await Task.sleep(for: .seconds(wait))
                        while once.isWaiting {
                            if await answer() { return once.finish(.success(())) }
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                    }
                }
            }
        }
    }

    private func storeKnowsItsSales() async throws {
        try await storeKnows("Listing what the test store sold") {
            for await _ in Transaction.currentEntitlements {}
            return true
        }
    }

    /// The same three questions that Orbit asks about a purchase that ended.
    private func storeKnowsTheEnd(of productID: String) async throws {
        try await storeKnows("Hearing from the test store that \(productID) ended") {
            for await result in Transaction.currentEntitlements where result.unsafePayloadValue.productID == productID {
                return false
            }
            guard let newest = await Transaction.latest(for: productID)?.unsafePayloadValue else { return false }
            _ = await newest.subscriptionStatus
            return newest.revocationDate != nil || (newest.expirationDate.map { $0 <= .now } ?? false)
        }
    }

    private struct TooSlow: Error, CustomStringConvertible {
        let what: String
        var description: String { what }
    }

    /// Names the step that hangs, instead of letting the whole test run out.
    private func within<T: Sendable>(
        _ seconds: Double, _ what: String, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            Task { do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) } }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.finish(.failure(TooSlow(what: "\(what) took over \(Int(seconds)) s")))
            }
        }
    }

    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = continuation }
        var isWaiting: Bool { lock.withLock { continuation != nil } }
        func finish(_ result: Result<T, any Error>) {
            let waiting = lock.withLock { defer { continuation = nil }; return continuation }
            waiting?.resume(with: result)
        }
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
        // Each question has its own limit inside PurchaseManager.
        let deadline = Date.now + 25
        while .now < deadline {
            await purchases.refreshEntitlements()
            if condition(purchases) { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTFail(what)
    }

    func testLifetimeGivesProUntilItIsRefunded() async throws {
        let transactionID = try await buy(PurchaseManager.lifetimeID)
        try await storeKnowsItsSales()
        let purchases = await purchases("Lifetime gave no Pro") { $0.hasLifetime }
        XCTAssertTrue(purchases.isPremium)
        try session.refundTransaction(identifier: UInt(transactionID))
        try await storeKnowsTheEnd(of: PurchaseManager.lifetimeID)
        await wait("A refund kept Pro", purchases) { !$0.isPremium }
    }

    func testASubscriptionGivesProUntilItExpires() async throws {
        _ = try await buy(PurchaseManager.yearlyID)
        try await storeKnowsItsSales()
        let purchases = await purchases("Yearly gave no Pro") { $0.activeProductID == PurchaseManager.yearlyID }
        try session.expireSubscription(productIdentifier: PurchaseManager.yearlyID)
        try await storeKnowsTheEnd(of: PurchaseManager.yearlyID)
        await wait("An ended subscription kept Pro", purchases) { !$0.isPremium }
    }
}
#endif
