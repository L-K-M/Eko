import EkoCore
import UserNotifications
import XCTest

final class NotificationCoordinatorTests: XCTestCase {
    private let center = FakeNotificationCenter()

    /// A phone that is unpaired takes its banners along, and only its own.
    func testRemovingAPhoneTakesBackItsBannersAndSummaries() async throws {
        let store = try EkoStore(path: temporaryDatabasePath())
        let coordinator = await makeCoordinator(store: store)
        let old = try pairPhone("old", in: store)
        let other = try pairPhone("other", in: store)
        for (deviceID, name) in [(old, "old"), (other, "other")] {
            await coordinator.handleCommittedEvent(posted(deviceID: deviceID), deviceName: name)
            await coordinator.postBacklogSummary(summary(deviceID: deviceID, name: name))
        }
        XCTAssertEqual(center.titles, ["Messages · old", "Messages · other", "old", "other"])

        try store.forgetWithoutNotifying(deviceID: old)
        await coordinator.removeDelivered(deviceID: old)

        XCTAssertEqual(center.titles, ["Messages · other", "other"])
    }

    /// Notification Center can still be busy with a banner while its phone is removed.
    func testABannerOnItsWayIsTakenBackToo() async throws {
        let store = try EkoStore(path: temporaryDatabasePath())
        let coordinator = await makeCoordinator(store: store)
        for show in [
            { await coordinator.handleCommittedEvent(self.posted(deviceID: $0), deviceName: "old") },
            { await coordinator.postBacklogSummary(self.summary(deviceID: $0, name: "old")) },
        ] as [(String) async -> Void] {
            let old = try pairPhone("old", in: store)
            center.whileAdding = {
                try? store.forgetWithoutNotifying(deviceID: old)
                await coordinator.removeDelivered(deviceID: old)
            }
            await show(old)
            XCTAssertNil(try store.device(id: old))
            XCTAssertEqual(center.titles, [])
        }
    }

    private func makeCoordinator(store: EkoStore) async -> NotificationCoordinator {
        NotificationCoordinator(
            scheduler: center,
            store: store,
            clipboard: await ClipboardController(),
            strings: NotificationStrings(copyCodeAction: "Copy", backlogTitle: { $0 }, backlogBody: { "\($0) and \($1)" }),
            openPanel: { _, _ in }
        )
    }

    private func pairPhone(_ name: String, in store: EkoStore) throws -> String {
        let certificate = Data(name.utf8)
        _ = try store.confirmPairing(
            hello: testHello(certificateDER: certificate),
            certificateDER: certificate,
            initialCursor: 0,
            negotiatedProtocol: 1,
            endpoint: nil
        )
        return EkoCrypto.fingerprint(of: certificate)
    }

    private func summary(deviceID: String, name: String) -> BacklogSummary {
        BacklogSummary(deviceID: deviceID, deviceName: name, notificationCount: 2, otpCount: 1)
    }

    private func posted(deviceID: String) -> IngestOutcome {
        IngestOutcome(
            deviceID: deviceID,
            generation: testGenerationA,
            sequence: 1,
            kind: .posted,
            notificationKey: "key",
            appPackage: "com.example.messages",
            appLabel: "Messages",
            title: "Sender",
            body: "Text",
            otpCode: nil,
            otpBannerEligible: false,
            replayed: false,
            dndSuppressed: false,
            duplicate: false
        )
    }
}

/// Keeps what it is given, the way Notification Center does until something is taken back.
private final class FakeNotificationCenter: UserNotificationScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [UNNotificationRequest] = []
    /// What happens before a new banner is there.
    var whileAdding: (() async -> Void)?

    var titles: [String] {
        lock.withLock { requests.map(\.content.title).sorted() }
    }

    func requestProvisionalAuthorization() async throws -> Bool { true }
    func install(categories: Set<UNNotificationCategory>) {}

    func add(_ request: UNNotificationRequest) async throws {
        await whileAdding?()
        lock.withLock { requests.append(request) }
    }

    func delivered() async -> [DeliveredBanner] {
        lock.withLock {
            requests.map {
                DeliveredBanner(identifier: $0.identifier, deviceID: $0.content.userInfo["device_id"] as? String)
            }
        }
    }

    func removeDelivered(identifiers: [String]) {
        lock.withLock { requests.removeAll { identifiers.contains($0.identifier) } }
    }
}
