import CloudKit
import Foundation

/// The user's private iCloud database. No server of ours, and we cannot read it. Apple holds the keys unless the user turned on Advanced Data Protection.
public struct CloudLinkStore: LinkStore {
    public static let containerID = "iCloud.com.sabainow.Sabai"
    private static let zoneID = CKRecordZone.ID(zoneName: "Link")
    private static let type = "Item"
    private let database: CKDatabase

    public init() { database = CKContainer(identifier: Self.containerID).privateCloudDatabase }

    public static func signedIn() async -> Bool { (try? await CKContainer(identifier: containerID).accountStatus()) == .available }

    public func prepare() async throws { _ = try await database.save(CKRecordZone(zoneID: Self.zoneID)) }

    public func removeAll() async throws {
        do { _ = try await Self.linked { try await database.deleteRecordZone(withID: Self.zoneID) } } catch is LinkIsOff {}   // already gone
    }

    /// A missing zone is how either device learns that the link is off.
    private static func linked<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone { throw LinkIsOff() }
    }

    /// A notification on the phone when the Mac adds something to approve. It says nothing about the content.
    public func notifyAboutApprovals() async throws {
        let sub = CKQuerySubscription(recordType: Self.type, predicate: NSPredicate(format: "kind == %@", LinkItem.Kind.approval.rawValue),
                                      subscriptionID: "new-approval", options: .firesOnRecordCreation)
        sub.zoneID = Self.zoneID
        let info = CKSubscription.NotificationInfo()
        info.alertBody = "Something is waiting for you."; info.soundName = "default"
        sub.notificationInfo = info
        _ = try await database.save(sub)
    }

    /// ponytail: reads the whole small zone each time; keep a change token if old items are ever kept longer than a few days.
    public func all() async throws -> [LinkItem] {
        var items: [LinkItem] = [], token: CKServerChangeToken?, more = true
        while more {
            let from = token
            let page = try await Self.linked { try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: from) }
            items += page.modificationResultsByID.values.compactMap { try? $0.get().record }.compactMap(Self.item)
            token = page.changeToken; more = page.moreComing
        }
        return items
    }

    public func add(_ item: LinkItem) async throws {
        _ = try await Self.linked { try await database.save(Self.fill(CKRecord(recordType: Self.type, recordID: Self.recordID(item.id)), with: item)) }
    }

    /// Reads, compares, then saves with the change tag that was read: if any device saved in between, iCloud refuses.
    public func replace(_ old: LinkItem, with new: LinkItem) async throws -> Bool {
        let record = try await Self.linked { try await database.record(for: Self.recordID(old.id)) }
        guard Self.item(record) == old else { return false }
        let saved = try await database.modifyRecords(saving: [Self.fill(record, with: new)], deleting: [], savePolicy: .ifServerRecordUnchanged)
        do { for result in saved.saveResults.values { _ = try result.get() }; return true }
        catch let error as CKError where error.code == .serverRecordChanged { return false }
    }

    public func remove(_ ids: [String]) async throws {
        let result = try await database.modifyRecords(saving: [], deleting: ids.map(Self.recordID))
        for one in result.deleteResults.values {   // the other device may have deleted it first
            do { try one.get() } catch let error as CKError where error.code == .unknownItem {}
        }
    }

    private static func recordID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: id, zoneID: zoneID) }

    /// Dates go in as whole milliseconds, so what comes back equals what was saved. Text goes in iCloud's encrypted fields; kind, state and dates do not.
    static func fill(_ record: CKRecord, with item: LinkItem) -> CKRecord {
        record["kind"] = item.kind.rawValue
        record["state"] = item.state.rawValue
        record["createdMs"] = ms(item.created)
        record["expiresMs"] = ms(item.expires)
        for (key, text) in [("title", item.title), ("body", item.body), ("effect", item.effect), ("result", item.result)] {
            record.encryptedValues[key] = text
        }
        return record
    }

    static func item(_ record: CKRecord) -> LinkItem? {
        guard let kind = (record["kind"] as? String).flatMap(LinkItem.Kind.init), let state = (record["state"] as? String).flatMap(LinkItem.State.init),
              let created = record["createdMs"] as? Int64, let expires = record["expiresMs"] as? Int64 else { return nil }
        func text(_ key: String) -> String { record.encryptedValues[key] as? String ?? "" }
        return LinkItem(id: record.recordID.recordName, kind: kind, title: text("title"), body: text("body"), effect: text("effect"),
                        state: state, result: text("result"), created: date(created), expires: date(expires))
    }

    private static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    private static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
}
