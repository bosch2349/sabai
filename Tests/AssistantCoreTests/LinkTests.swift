import CloudKit
import XCTest
@testable import AssistantCore

private actor RunCount { var n = 0; func add() { n += 1 } }
private struct Boom: Error {}

final class LinkTests: XCTestCase {
    private let approval = LinkItem(id: "a", kind: .approval, title: "Reply", body: "Hi")

    func testDecidingWorksOnceAndNotAfterExpiry() {
        let yes = approval.decided(approve: true)
        XCTAssertEqual(yes?.state, .approved)
        XCTAssertNil(yes?.decided(approve: false))
        XCTAssertNil(approval.decided(approve: true, now: approval.expires))
        XCTAssertNil(LinkItem(kind: .news, title: "n", body: "").decided(approve: true))
    }

    func testOnlyApprovedOrAskedThingsRun() {
        XCTAssertNil(approval.claimed())
        XCTAssertNil(approval.decided(approve: false)?.claimed())
        XCTAssertEqual(approval.decided(approve: true)?.claimed()?.state, .running)
        XCTAssertNil(approval.decided(approve: true)?.claimed(now: approval.expires), "an old approval has no effect")
        XCTAssertEqual(LinkItem(kind: .question, title: "q", body: "").claimed()?.state, .running)
        XCTAssertNil(LinkItem(kind: .news, title: "n", body: "").claimed())
    }

    func testTwoWorkersRunAnApprovalOnce() async throws {
        let store = MemoryLinkStore([approval.decided(approve: true)!]), count = RunCount()
        let worker = LinkWorker(store: store) { _ in await count.add(); return "Saved." }
        async let one = worker.step(), two = worker.step(), three = worker.step()
        let total = try await one.count + two.count + three.count
        let ran = await count.n, left = try await store.all()
        XCTAssertEqual(total, 1); XCTAssertEqual(ran, 1)
        XCTAssertEqual(left.first?.state, .done); XCTAssertEqual(left.first?.result, "Saved.")
    }

    func testAFailureIsNotRetried() async throws {
        let store = MemoryLinkStore([approval.decided(approve: true)!]), count = RunCount()
        let worker = LinkWorker(store: store) { _ in await count.add(); throw Boom() }
        try await worker.step(); try await worker.step()
        let ran = await count.n, left = try await store.all()
        XCTAssertEqual(ran, 1); XCTAssertEqual(left.first?.state, .failed)
    }

    func testAHalfDoneItemIsReportedNotRunAgain() async throws {
        let store = MemoryLinkStore([approval.decided(approve: true)!.claimed()!]), count = RunCount()
        let worker = LinkWorker(store: store) { _ in await count.add(); return "" }
        try await worker.recover(); try await worker.step()
        let ran = await count.n, left = try await store.all()
        XCTAssertEqual(ran, 0); XCTAssertEqual(left.first?.state, .failed)
    }

    func testAStaleCopyCannotOverwrite() async throws {
        let store = MemoryLinkStore([approval])
        let first = try await store.replace(approval, with: approval.decided(approve: false)!)
        let second = try await store.replace(approval, with: approval.decided(approve: true)!)
        XCTAssertTrue(first); XCTAssertFalse(second)
    }

    func testARecordKeepsEveryField() {
        var item = approval; item.effect = "Saves a draft."; item.result = "r"
        let record = CloudLinkStore.fill(CKRecord(recordType: "Item", recordID: CKRecord.ID(recordName: "a")), with: item)
        let back = CloudLinkStore.item(record)
        XCTAssertEqual(back?.title, "Reply"); XCTAssertEqual(back?.effect, "Saves a draft."); XCTAssertEqual(back?.result, "r")
        XCTAssertEqual(back.flatMap { CloudLinkStore.item(CloudLinkStore.fill(record, with: $0)) }, back)
    }
}

/// iCloud that can be out of reach.
private actor Cloud: LinkStore {
    let inner = MemoryLinkStore(nil); var online = true; private(set) var opened = 0
    func set(_ on: Bool) { online = on }
    private func reach() throws { if !online { throw Boom() } }
    func prepare() async throws { try reach(); opened += 1; await inner.prepare() }
    func removeAll() async throws { try reach(); await inner.removeAll() }
    func all() async throws -> [LinkItem] { try reach(); return try await inner.all() }
    func add(_ item: LinkItem) async throws { try reach(); try await inner.add(item) }
    func replace(_ old: LinkItem, with new: LinkItem) async throws -> Bool { try reach(); return try await inner.replace(old, with: new) }
    func remove(_ ids: [String]) async throws { try reach(); try await inner.remove(ids) }
    var items: [LinkItem]? { get async { try? await inner.all() } }   // nil: no storage at all
}

@MainActor final class PhoneLinkTests: XCTestCase {
    private let cloud = Cloud()
    private let defaults = UserDefaults(suiteName: "link-\(UUID().uuidString)")!
    private let news = LinkItem(id: "n", kind: .news, title: "News", body: "Secret")

    private func link(signedIn: Bool = true, pause: Double = 60) -> PhoneLink {
        PhoneLink(store: cloud, defaults: defaults, pause: pause, signedIn: { signedIn }, first: { [news] in [news] }) { _ in "Done." }
    }

    func testNothingGoesToICloudBeforeTheUserAgrees() async {
        let link = link(); await link.start(); await link.cycle()
        let opened = await cloud.opened
        XCTAssertEqual(link.state, .off); XCTAssertEqual(opened, 0)
    }

    func testTurningItOnIsKeptAndTurningItOffDeletesEverything() async {
        let one = link(); await one.turnOn()
        var items = await cloud.items
        XCTAssertEqual(one.state, .on); XCTAssertEqual(items?.map(\.id), ["n"]); XCTAssertEqual(one.count, 1); XCTAssertFalse(one.leftovers)
        let next = link(); await next.start(); XCTAssertEqual(next.state, .on)
        await next.turnOff(); items = await cloud.items
        XCTAssertEqual(next.state, .off); XCTAssertNil(items); XCTAssertEqual(next.count, 0); XCTAssertFalse(next.leftovers)
        let third = link(); await third.start(); XCTAssertEqual(third.state, .off)
    }

    func testWhatCannotBeDeletedNowIsDeletedLaterAlsoAfterARestart() async {
        let one = link(); await one.turnOn(); await cloud.set(false); await one.turnOff()
        XCTAssertEqual(one.state, .off); XCTAssertTrue(one.leftovers)
        await cloud.set(true)
        let next = link(); await next.start(); XCTAssertEqual(next.state, .off, "not on again"); XCTAssertTrue(next.leftovers)
        await next.cycle()
        let items = await cloud.items
        XCTAssertNil(items); XCTAssertFalse(next.leftovers)
    }

    func testItTriesAgainByItself() async {
        let link = link(pause: 0.02); await link.turnOn(); await cloud.set(false); await link.turnOff(); await cloud.set(true)
        for _ in 0..<200 where link.leftovers { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(link.leftovers)
    }

    func testItemsOlderThanADayAreDeletedAndYoungerOnesStay() async throws {
        let link = link(); await link.turnOn()
        let asked = LinkItem(id: "q", kind: .question, title: "q", body: "?", created: news.created.addingTimeInterval(3600))
        try await cloud.add(asked)
        let expires = news.expires
        await link.cycle(now: { expires.addingTimeInterval(-1) }); var ids = await cloud.items?.map(\.id).sorted(); XCTAssertEqual(ids, ["n", "q"])
        await link.cycle(now: { expires }); ids = await cloud.items?.map(\.id); XCTAssertEqual(ids, ["q"]); XCTAssertEqual(link.count, 1)
    }

    func testNewTermsNeedANewAgreement() async {
        let one = link(); await one.turnOn(); defaults.set(PhoneLink.terms + 1, forKey: "phoneLinkTerms")
        let next = link(); await next.start(); XCTAssertEqual(next.state, .off)
        await next.cycle(); let items = await cloud.items; XCTAssertNil(items)
    }

    func testProblemsAreSaid() async {
        let out = link(signedIn: false); await out.turnOn(); let opened = await cloud.opened
        XCTAssertEqual(out.state, .off); XCTAssertNotNil(out.notice); XCTAssertEqual(opened, 0)
        await cloud.set(false); let away = link(); await away.turnOn(); XCTAssertEqual(away.state, .off); XCTAssertEqual(away.notice, PhoneLink.unreachable)
        await cloud.set(true); let on = link(); await on.turnOn(); try? await cloud.removeAll(); await on.cycle()
        XCTAssertEqual(on.state, .off, "deleted elsewhere"); XCTAssertNotNil(on.notice)
        let again = link(); await again.start(); XCTAssertEqual(again.state, .off)
    }

    func testThePhoneCannotAskWhileTheLinkIsOff() async {
        let link = link(); await link.turnOn(); await link.turnOff()
        do { try await cloud.add(news); XCTFail() } catch { XCTAssertTrue(error is LinkIsOff) }
    }

    func testWithoutAStoreThereIsNoLink() async {
        defaults.set(PhoneLink.terms, forKey: "phoneLinkTerms")
        let link = PhoneLink(store: nil, defaults: defaults) { _ in "" }; await link.start(); await link.turnOn()
        XCTAssertFalse(link.available); XCTAssertEqual(link.state, .off)
    }
}
