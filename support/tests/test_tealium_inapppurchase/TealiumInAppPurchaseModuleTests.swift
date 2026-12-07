//
//  TealiumInAppPurchaseModuleTests.swift
//  tealium-swift
//
//  Copyright © 2016 Tealium, Inc. All rights reserved.
//

@testable import TealiumInAppPurchase
@testable import TealiumCore
import StoreKit
import StoreKitTest
import XCTest

private let productId = "com.tealium.iOSTealiumTestApp.product1"

/// Feeds the manager transactions instead of StoreKit, so the tracking rules are tested without StoreKit Testing.
private final class FakeTransactionSource: InAppPurchaseTransactionSource, @unchecked Sendable {
    private let updatesStream: AsyncStream<InAppPurchaseVerification>
    private let updatesContinuation: AsyncStream<InAppPurchaseVerification>.Continuation
    private let unfinishedResults: [InAppPurchaseVerification]

    init(unfinished: [InAppPurchaseVerification] = []) {
        var continuation: AsyncStream<InAppPurchaseVerification>.Continuation?
        updatesStream = AsyncStream { continuation = $0 }
        updatesContinuation = continuation!
        unfinishedResults = unfinished
    }

    func updates() -> AsyncStream<InAppPurchaseVerification> {
        updatesStream
    }

    func unfinished() -> AsyncStream<InAppPurchaseVerification> {
        let results = unfinishedResults
        return AsyncStream { continuation in
            results.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    /// Emits a result as if StoreKit had sent it on `Transaction.updates`.
    func emit(_ result: InAppPurchaseVerification) {
        updatesContinuation.yield(result)
    }
}

// fulfillment(of:timeout:) is only available from iOS 16 / tvOS 16.
/// Covers the tracking rules: which transactions count, the dedup, the pruning of the stored ids and their persistence.
@available(iOS 16, tvOS 16, *)
class InAppPurchaseManagerTests: XCTestCase {

    // Written on the manager's Task threads and read on the test thread, so always access them through the lock.
    private let lock = NSLock()
    private var tracked = [TealiumTrackRequest]()
    private var onTrack: ((TealiumTrackRequest) -> Void)?

    private var trackedRequests: [TealiumTrackRequest] {
        lock.lock()
        defer { lock.unlock() }
        return tracked
    }

    private func trackedCount(forId id: UInt64) -> Int {
        trackedRequests.filter { $0.trackDictionary["purchase_order_id"] as? String == String(id) }.count
    }

    private let purchaseDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeTransaction(id: UInt64 = 1,
                                 revocationDate: Date? = nil,
                                 isUpgraded: Bool = false,
                                 ownershipType: Transaction.OwnershipType = .purchased) -> InAppPurchaseTransaction {
        InAppPurchaseTransaction(id: id,
                                 productID: productId,
                                 purchaseDate: purchaseDate,
                                 purchasedQuantity: 2,
                                 revocationDate: revocationDate,
                                 isUpgraded: isUpgraded,
                                 ownershipType: ownershipType)
    }

    /// Creates a manager and waits for its startup pass over the unfinished transactions, including the pruning that follows it.
    private func startManager(storage: TealiumDiskStorageProtocol = MockTealiumDiskStorage(),
                              source: FakeTransactionSource = FakeTransactionSource(),
                              withDelegate: Bool = true) async -> InAppPurchaseManager {
        let manager = InAppPurchaseManager(delegate: withDelegate ? self : nil,
                                           diskStorage: storage,
                                           logger: nil,
                                           transactionSource: source)
        await manager.unfinishedTask?.value
        return manager
    }

    /// Emits the results on `Transaction.updates`, followed by a valid sentinel purchase, and waits until the sentinel is tracked.
    /// The updates are handled in order, so by then every result before it has been handled too.
    private func emitAndWait(_ results: [InAppPurchaseVerification], on source: FakeTransactionSource) async {
        let sentinelId: UInt64 = 999
        let sentinelTracked = expectation(description: "Sentinel tracked")
        lock.lock()
        onTrack = { request in
            if request.trackDictionary["purchase_order_id"] as? String == String(sentinelId) {
                sentinelTracked.fulfill()
            }
        }
        lock.unlock()
        results.forEach { source.emit($0) }
        source.emit(.verified(makeTransaction(id: sentinelId)))
        await fulfillment(of: [sentinelTracked], timeout: 5.0)
    }

    private func persistedIds(_ storage: MockTealiumDiskStorage) -> Set<UInt64>? {
        storage.retrieve(as: [UInt64].self).map(Set.init)
    }

    // MARK: Tracking

    func testUpdateIsAutotracked() async throws {
        let source = FakeTransactionSource()
        let manager = await startManager(source: source)
        await emitAndWait([.verified(makeTransaction(id: 1))], on: source)
        withExtendedLifetime(manager) {}

        let requests = trackedRequests.filter { $0.trackDictionary["purchase_order_id"] as? String == "1" }
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.event, "in_app_purchase")
        let data = request.trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, true)
        XCTAssertEqual(data["purchase_skus"] as? String, productId)
        XCTAssertEqual(data["purchase_quantity"] as? Int, 2)
        XCTAssertEqual(data["purchase_timestamp"] as? Date, purchaseDate)
    }

    func testUnfinishedTransactionIsTrackedAtStart() async throws {
        let manager = await startManager(source: FakeTransactionSource(unfinished: [.verified(makeTransaction(id: 1))]))
        withExtendedLifetime(manager) {}

        XCTAssertEqual(trackedRequests.count, 1)
        let data = try XCTUnwrap(trackedRequests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, true)
        XCTAssertEqual(data["purchase_order_id"] as? String, "1")
    }

    func testManualTrackIsNotAutotracked() async throws {
        let manager = await startManager()
        manager.handle(.verified(makeTransaction(id: 1)), autotracked: false)

        XCTAssertEqual(trackedRequests.count, 1)
        let data = try XCTUnwrap(trackedRequests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, false)
        XCTAssertEqual(data["purchase_order_id"] as? String, "1")
        XCTAssertEqual(data["purchase_skus"] as? String, productId)
    }

    // MARK: Which transactions count

    func testUnverifiedTransactionIsNotTracked() async {
        let manager = await startManager()
        manager.handle(.unverified(id: 1, error: .invalidSignature), autotracked: false)
        XCTAssertTrue(trackedRequests.isEmpty)
    }

    func testRevokedTransactionIsNotTracked() async {
        let manager = await startManager()
        manager.handle(.verified(makeTransaction(revocationDate: purchaseDate)), autotracked: false)
        XCTAssertTrue(trackedRequests.isEmpty)
    }

    func testUpgradedTransactionIsNotTracked() async {
        let manager = await startManager()
        manager.handle(.verified(makeTransaction(isUpgraded: true)), autotracked: false)
        XCTAssertTrue(trackedRequests.isEmpty)
    }

    func testFamilySharedTransactionIsNotTracked() async {
        let manager = await startManager()
        manager.handle(.verified(makeTransaction(ownershipType: .familyShared)), autotracked: false)
        XCTAssertTrue(trackedRequests.isEmpty)
    }

    func testUpdatesApplyTheSameRules() async {
        let source = FakeTransactionSource()
        let manager = await startManager(source: source)
        await emitAndWait([
            .unverified(id: 1, error: .invalidSignature),
            .verified(makeTransaction(id: 2, revocationDate: purchaseDate)),
            .verified(makeTransaction(id: 3, isUpgraded: true)),
            .verified(makeTransaction(id: 4, ownershipType: .familyShared)),
        ], on: source)
        withExtendedLifetime(manager) {}

        XCTAssertEqual(trackedRequests.map { $0.trackDictionary["purchase_order_id"] as? String }, ["999"])
    }

    // MARK: Dedup

    func testSameTransactionTrackedTwiceProducesOneEvent() async {
        let manager = await startManager()
        manager.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        manager.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        XCTAssertEqual(trackedCount(forId: 1), 1)
    }

    func testUpdateAfterManualTrackProducesOneEvent() async throws {
        let source = FakeTransactionSource()
        let manager = await startManager(source: source)
        manager.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        await emitAndWait([.verified(makeTransaction(id: 1))], on: source)

        XCTAssertEqual(trackedCount(forId: 1), 1)
        let data = try XCTUnwrap(trackedRequests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, false)
    }

    func testTrackedIdsPersistAcrossManagerRestarts() async {
        // The transaction stays unfinished, which is the case where StoreKit re-delivers it on the next launch.
        let unfinished: [InAppPurchaseVerification] = [.verified(makeTransaction(id: 1))]
        let storage = MockTealiumDiskStorage()
        let first = await startManager(storage: storage, source: FakeTransactionSource(unfinished: unfinished))
        XCTAssertEqual(trackedCount(forId: 1), 1)

        let second = await startManager(storage: storage, source: FakeTransactionSource(unfinished: unfinished))
        second.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        withExtendedLifetime(first) {}
        XCTAssertEqual(trackedCount(forId: 1), 1)
    }

    func testPreviouslyTrackedTransactionIsNotTrackedAgain() async {
        let storage = MockTealiumDiskStorage()
        storage.storedData = AnyCodable([UInt64(1)])
        let manager = await startManager(storage: storage, source: FakeTransactionSource(unfinished: [.verified(makeTransaction(id: 1))]))
        withExtendedLifetime(manager) {}

        XCTAssertTrue(trackedRequests.isEmpty)
    }

    func testTrackWithoutDelegateDoesNotRecordId() async {
        let storage = MockTealiumDiskStorage()
        let withoutDelegate = await startManager(storage: storage, withDelegate: false)
        withoutDelegate.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        XCTAssertTrue(trackedRequests.isEmpty)

        let withDelegate = await startManager(storage: storage)
        withDelegate.handle(.verified(makeTransaction(id: 1)), autotracked: false)
        XCTAssertEqual(trackedCount(forId: 1), 1)
    }

    // MARK: Pruning

    func testStaleIdsAreDropped() async {
        let storage = MockTealiumDiskStorage()
        storage.storedData = AnyCodable([UInt64(9_000_001)])
        let manager = await startManager(storage: storage)
        withExtendedLifetime(manager) {}

        XCTAssertEqual(persistedIds(storage), [])
    }

    func testUnfinishedIdsAreKeptEvenWithoutDelegate() async {
        let storage = MockTealiumDiskStorage()
        storage.storedData = AnyCodable([UInt64(1), UInt64(2), UInt64(9_000_001)])
        // Unverified ids are kept too, because StoreKit can still re-deliver the transaction verified later.
        let source = FakeTransactionSource(unfinished: [.verified(makeTransaction(id: 1)), .unverified(id: 2, error: .invalidSignature)])
        let manager = await startManager(storage: storage, source: source, withDelegate: false)
        withExtendedLifetime(manager) {}

        XCTAssertEqual(persistedIds(storage), [1, 2])
    }

    func testSessionIdsSurviveAPrune() async {
        let storage = MockTealiumDiskStorage()
        let manager = await startManager(storage: storage)
        XCTAssertTrue(manager.recordNewId(7))
        manager.pruneIds(keeping: [])

        XCTAssertEqual(persistedIds(storage), [7])
    }

    // MARK: Real critical storage

    private func makeIsolatedConfig(diskStorageEnabled: Bool) -> TealiumConfig {
        // The account is immutable, so the unique one is passed at creation to keep the storage away from other tests.
        let config = TealiumConfig(account: "iap-\(UUID().uuidString)", profile: TealiumTestValue.profile, environment: TealiumTestValue.environment)
        config.diskStorageEnabled = diskStorageEnabled
        return config
    }

    // Module B's own startup scan would track the transaction again if module A's id wasn't persisted in a place B can read.
    private func assertTransactionTrackedOnceAcrossModules(config: TealiumConfig) async {
        let unfinished: [InAppPurchaseVerification] = [.verified(makeTransaction(id: 1))]
        func startModule() async -> InAppPurchaseModule {
            let module = InAppPurchaseModule(context: TestTealiumHelper.context(with: config),
                                             delegate: self,
                                             diskStorage: nil,
                                             transactionSource: FakeTransactionSource(unfinished: unfinished)) { _ in }
            await module.manager?.unfinishedTask?.value
            return module
        }
        let moduleA = await startModule()
        let moduleB = await startModule()
        withExtendedLifetime(moduleA) {}
        withExtendedLifetime(moduleB) {}

        XCTAssertEqual(trackedCount(forId: 1), 1)
    }

    func testTrackedIdsPersistInUserDefaultsWhenDiskStorageIsDisabled() async {
        let config = makeIsolatedConfig(diskStorageEnabled: false)
        let suiteName = TealiumDiskStorage.filePath(forConfig: config, name: ModuleNames.inapppurchase.lowercased())
        addTeardownBlock { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        await assertTransactionTrackedOnceAcrossModules(config: config)
    }

    func testTrackedIdsPersistOnDiskWhenDiskStorageIsEnabled() async {
        let config = makeIsolatedConfig(diskStorageEnabled: true)
        addTeardownBlock {
            let cleanup = self.expectation(description: "Storage deleted")
            // Held in a variable because the storage only keeps a weak reference to itself while the deletion runs.
            let storage = TealiumDiskStorage(config: config, forModule: ModuleNames.inapppurchase.lowercased())
            storage.delete { _, _, _ in cleanup.fulfill() }
            self.wait(for: [cleanup], timeout: 5.0)
        }
        await assertTransactionTrackedOnceAcrossModules(config: config)
    }

    // MARK: Accessor

    func testInAppPurchaseAccessorIsNotNilWhenCollectorIsSet() {
        let expect = expectation(description: "InAppPurchase not nil")
        let config = TestTealiumHelper().getConfig()
        config.collectors = [Collectors.InAppPurchase]
        var tealium: Tealium?
        tealium = Tealium(config: config) { _ in
            XCTAssertNotNil(tealium?.inAppPurchase)
            expect.fulfill()
        }
        TealiumQueues.backgroundSerialQueue.sync {
            wait(for: [expect], timeout: 1.0)
        }
        TealiumInstanceManager.shared.removeInstance(config: config)
        tealium = nil
    }
}

@available(iOS 16, tvOS 16, *)
extension InAppPurchaseManagerTests: ModuleDelegate {
    func processRemoteCommandRequest(_ request: TealiumRequest) { }

    func requestTrack(_ track: TealiumTrackRequest) {
        lock.lock()
        tracked.append(track)
        let onTrack = self.onTrack
        lock.unlock()
        onTrack?(track)
    }

    func requestDequeue(reason: String) { }
}

// SKTestSession.buyProduct(identifier:) is only available from iOS 17 / tvOS 17.
/// Checks the wiring to StoreKit itself (`Transaction.updates`, `Transaction.unfinished` and the public `track(_:)`) against
/// StoreKit Testing. The tracking rules are covered by `InAppPurchaseManagerTests`.
///
/// Skipped when `TEALIUM_SKIP_STOREKIT_TESTS` is set, as on CI: in the first test process on a newly created simulator,
/// `Product.products(for:)` returns nothing and `SKTestSession.buyProduct(identifier:)` throws `unknown`, whatever the test does.
@available(iOS 17, tvOS 17, *)
class InAppPurchaseModuleTests: XCTestCase {

    var module: InAppPurchaseModule?
    var session: SKTestSession!
    // Written on the StoreKit Task thread and read on the test thread, so always access it through the lock.
    private let lock = NSLock()
    private var tracked = [TealiumTrackRequest]()

    var trackedRequests: [TealiumTrackRequest] {
        lock.lock()
        defer { lock.unlock() }
        return tracked
    }

    override func setUp() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["TEALIUM_SKIP_STOREKIT_TESTS"] != nil,
                      "StoreKit Testing is unreliable on CI; run these tests locally.")
        session = try SKTestSession(configurationFileNamed: "StoreKitTesting")
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDownWithError() throws {
        module = nil
        session = nil
    }

    // SKTestSession.buyProduct(identifier:) can return before the purchase shows up in Transaction.unfinished, which the module's
    // startup pass reads. Waits until it's there, so the test doesn't depend on how quickly StoreKit catches up.
    private func buyUnfinishedProduct() async throws -> Transaction {
        let transaction = try await session.buyProduct(identifier: productId)
        for _ in 0..<50 {
            for await case .verified(let unfinished) in Transaction.unfinished where unfinished.id == transaction.id {
                return transaction
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Transaction \(transaction.id) never showed up in Transaction.unfinished")
        return transaction
    }

    // Waits for the module's startup pass over Transaction.unfinished, so the pass can't pick up a purchase the test makes afterwards.
    private func startModule() async {
        let config = TestTealiumHelper().getConfig()
        // In-memory storage keeps persisted transaction ids from leaking across tests, since SKTestSession ids can repeat after clearTransactions().
        module = InAppPurchaseModule(context: TestTealiumHelper.context(with: config), delegate: self, diskStorage: MockTealiumDiskStorage()) { _ in }
        await module?.manager?.unfinishedTask?.value
    }

    // SKTestSession can emit a Product.purchase() result on Transaction.updates as well, and the dedup then drops the manual track.
    // Buying with no module running and finishing the purchase keeps both the updates listener and the startup pass of a module
    // created afterwards from tracking it first.
    private func purchaseWithoutListener() async throws -> Transaction {
        module = nil
        let products = try await Product.products(for: [productId])
        let product = try XCTUnwrap(products.first)
        var purchased: Transaction?
        if case .success(.verified(let transaction)) = try await product.purchase() {
            purchased = transaction
        }
        let transaction = try XCTUnwrap(purchased, "Purchase did not succeed")
        await transaction.finish()
        // In SKTestSession, Transaction.unfinished can still return the purchase right after finish(), and the startup pass of the
        // module created next would then autotrack it before the test's manual track. Finishing whatever is left prevents that.
        for await case .verified(let queued) in Transaction.unfinished {
            await queued.finish()
        }
        return transaction
    }

    func testAutotrackedPurchase() async throws {
        await startModule()
        // StoreKit has no signal for when the Transaction.updates subscription is live, and on a cold process the first event can be
        // emitted before it is. Buy again until one arrives, so the test checks the tracking and not the subscription timing.
        // Polls instead of waiting on an expectation, because a timed-out wait fails the test even when a later attempt succeeds.
        var bought = [Transaction]()
        for _ in 0..<5 where trackedRequests.isEmpty {
            bought.append(try await session.buyProduct(identifier: productId))
            for _ in 0..<20 where trackedRequests.isEmpty {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        let transaction = try XCTUnwrap(bought.first { String($0.id) == trackedRequests.first?.trackDictionary["purchase_order_id"] as? String })

        // Events from earlier attempts can still arrive late, so only the matched transaction's events are counted.
        let requests = trackedRequests.filter { $0.trackDictionary["purchase_order_id"] as? String == String(transaction.id) }
        XCTAssertEqual(requests.count, 1)
        let data = try XCTUnwrap(requests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, true)
        XCTAssertEqual(data["purchase_skus"] as? String, productId)
        XCTAssertEqual(data["purchase_quantity"] as? Int, 1)
        XCTAssertEqual(data["purchase_timestamp"] as? Date, transaction.purchaseDate)
    }

    func testUnfinishedTransactionFromBeforeStartIsTracked() async throws {
        // A listener started after a transaction arrived never gets it from Transaction.updates, so this covers Transaction.unfinished.
        let transaction = try await buyUnfinishedProduct()

        await startModule()

        let requests = trackedRequests
        XCTAssertEqual(requests.count, 1)
        let data = try XCTUnwrap(requests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, true)
        XCTAssertEqual(data["purchase_order_id"] as? String, String(transaction.id))
    }

    func testManuallyTrackedPurchase() async throws {
        let transaction = try await purchaseWithoutListener()
        await startModule()
        module?.track(.verified(transaction))

        let requests = trackedRequests
        XCTAssertEqual(requests.count, 1)
        let data = try XCTUnwrap(requests.first).trackDictionary
        XCTAssertEqual(data["autotracked"] as? Bool, false)
        XCTAssertEqual(data["purchase_order_id"] as? String, String(transaction.id))
        XCTAssertEqual(data["purchase_skus"] as? String, productId)
    }

    func testUnverifiedTransactionIsNotTracked() async throws {
        let transaction = try await purchaseWithoutListener()
        await startModule()
        module?.track(.unverified(transaction, .invalidSignature))
        XCTAssertTrue(trackedRequests.isEmpty)
    }

    // The revocation rule itself is covered by InAppPurchaseManagerTests. This checks that revocationDate is read from a real
    // refunded Transaction. It goes through track(_:) because, on Transaction.updates, a missing event can't be told apart from
    // a subscription that isn't live yet.
    func testRevokedTransactionIsNotTracked() async throws {
        let bought = try await purchaseWithoutListener()
        try session.refundTransaction(identifier: UInt(bought.id))

        // StoreKit may need a moment before the refund shows up on the latest transaction.
        var revoked: Transaction?
        for _ in 0..<20 {
            if case .verified(let latest)? = await Transaction.latest(for: productId), latest.revocationDate != nil {
                revoked = latest
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let transaction = try XCTUnwrap(revoked, "Refunded transaction never got a revocationDate")

        await startModule()
        module?.track(.verified(transaction))
        XCTAssertTrue(trackedRequests.isEmpty)
    }
}

@available(iOS 17, tvOS 17, *)
extension InAppPurchaseModuleTests: ModuleDelegate {
    func processRemoteCommandRequest(_ request: TealiumRequest) { }

    func requestTrack(_ track: TealiumTrackRequest) {
        lock.lock()
        tracked.append(track)
        lock.unlock()
    }

    func requestDequeue(reason: String) { }
}
