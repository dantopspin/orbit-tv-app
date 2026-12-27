import Foundation

/// One purchase that Apple verified, reduced to what decides about Pro.
struct OwnedPurchase: Equatable, Sendable {
    let productID: String
    /// Nil for something bought once.
    var expires: Date?
    var isRevoked = false
    var isUpgraded = false
    var isTrial = false
    var renews = true
}

/// What the verified purchases give the user at one moment.
struct ProAccess: Equatable, Sendable {
    private(set) var productIDs: Set<String> = []
    private(set) var activeProductID: String?
    private(set) var hasLifetime = false
    private(set) var hasActiveSubscription = false
    private(set) var paysBesidesLifetime = false
    private(set) var trialEnds: Date?
    /// The next moment at which a purchase runs out. Apple announces new
    /// transactions but not that one ended, so Orbit has to look again.
    private(set) var changes: Date?

    var isPro: Bool { !productIDs.isEmpty }

    init(_ purchases: [OwnedPurchase], at now: Date) {
        for purchase in purchases {
            guard PurchaseManager.proProductIDs.contains(purchase.productID),
                  !purchase.isRevoked, !purchase.isUpgraded,
                  purchase.expires.map({ $0 > now }) ?? true else { continue }
            productIDs.insert(purchase.productID)
            if let expires = purchase.expires { changes = min(changes ?? expires, expires) }

            if purchase.productID == PurchaseManager.lifetimeID {
                hasLifetime = true
            } else {
                hasActiveSubscription = true
                if activeProductID == nil { activeProductID = purchase.productID }
            }
            // A free trial's end is when the first charge happens.
            if purchase.productID == PurchaseManager.weeklyID, purchase.isTrial { trialEnds = purchase.expires }
        }

        // Lifetime never ends, so it outranks a subscription held next to it.
        // Apple doesn't cancel that subscription.
        if hasLifetime {
            activeProductID = PurchaseManager.lifetimeID
            paysBesidesLifetime = purchases.contains {
                $0.productID != PurchaseManager.lifetimeID && productIDs.contains($0.productID) && $0.renews
            }
        }
    }
}
