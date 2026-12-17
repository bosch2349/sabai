import AppKit
import CoreServices
import Foundation
import SQLite3

/// When the user last opened a subscription's website or app on this Mac. Read only after the user said yes, only for the subscriptions
/// in the list, and only the last day. Nothing is kept, and nothing leaves the Mac.
public struct LastOpened: Sendable {
    public struct Target: Equatable, Sendable { let key: String, name: String, site: String? }
    public enum Use: Equatable, Sendable { case recent, quiet(Date?) }   // quiet: not for `quietDays`; the day if it is known. No entry at all: cannot tell
    public struct Found: Equatable, Sendable {
        public var use: [String: Use] = [:]
        public var places: [String] = []   // where it could look
    }
    static let quietDays = 30.0, staleDays = 7.0
    /// Chrome and its relatives keep the same file. Safari's needs full access to the disk, which Sabai does not ask for.
    static let browsers = [("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"), ("Arc", "Arc/User Data")]

    let support: URL, apps: [URL]
    public init(support: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support"),
                apps: [URL] = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]) {
        self.support = support; self.apps = apps
    }

    public func look(_ targets: [Target], now: Date) -> Found {
        var found = Found(), days: [String: [Date?]] = [:]
        for (name, folder) in Self.browsers {
            let seen = histories(support.appendingPathComponent(folder)).compactMap { Self.visits($0, targets.compactMap(\.site), now) }
            guard !seen.isEmpty else { continue }
            found.places.append(name)
            // a visit always counts; "no visit" only from a history that covers the time asked about
            for target in targets { if let site = target.site { for one in seen where one.days[site] != nil || one.covers { days[target.key, default: []].append(one.days[site]) } } }
        }
        let opened = appDays(now)
        for target in targets { if let day = opened[Self.plain(target.name)] { days[target.key, default: []].append(day) } }
        found.use = days.mapValues { list in
            let last = list.compactMap { $0 }.max()
            return last.map { now.timeIntervalSince($0) <= Self.quietDays * 86400 } == true ? .recent : .quiet(last)
        }
        return found
    }

    /// Made up for the demo: nothing on the Mac is looked at.
    static func demo(_ targets: [Target]) -> Found {
        Found(use: Dictionary(targets.compactMap { one in ["CloudNote": Use.recent, "FitBuddy": .quiet(nil), "StreamBox": .quiet(nil)][one.name].map { (one.key, $0) } }, uniquingKeysWith: { first, _ in first }), places: ["Chrome"])
    }

    private func histories(_ folder: URL) -> [URL] {
        let profiles = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return profiles.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.map { folder.appendingPathComponent("\($0)/History") }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The last visit per site, and whether this history covers the time asked about: used lately, and not shorter. Nil when it could not be read.
    static func visits(_ file: URL, _ sites: [String], _ now: Date) -> (days: [String: Date], covers: Bool)? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        // ponytail: immutable, because the open browser holds the lock; visits of the last minutes may be missing
        guard sqlite3_open_v2(file.absoluteString + "?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        struct Unreadable: Error {}
        func day(_ sql: String, _ site: String? = nil) throws -> Date? {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Unreadable() }
            if let site { sqlite3_bind_text(statement, 1, site, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw Unreadable() }   // the browser may be writing: an error is not "no visit"
            guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER else { return nil }
            return Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1_000_000 - 11_644_473_600)   // microseconds since 1601
        }
        let host = "substr(rest, 1, instr(rest || '/', '/') - 1)"
        let sql = "SELECT MAX(last_visit_time) FROM (SELECT last_visit_time, substr(url, instr(url, '://') + 3) AS rest FROM urls WHERE url LIKE 'http%') WHERE \(host) = ?1 OR \(host) LIKE '%.' || ?1"
        do {
            var days: [String: Date] = [:]
            for site in Set(sites) { days[site] = try day(sql, site) }
            guard let first = try day("SELECT MIN(last_visit_time) FROM urls WHERE last_visit_time > 0"), let latest = try day("SELECT MAX(last_visit_time) FROM urls") else { return (days, false) }
            return (days, now.timeIntervalSince(first) >= quietDays * 86400 && now.timeIntervalSince(latest) <= staleDays * 86400)
        } catch { return nil }
    }

    /// An app that is running now is in use, however long ago it was opened.
    private func appDays(_ now: Date) -> [String: Date] {
        var days: [String: Date] = [:]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        for folder in apps {
            for app in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where app.pathExtension == "app" {
                let used = MDItemCreateWithURL(nil, app as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
                guard let day = running.contains(app.standardizedFileURL.path) ? now : used else { continue }
                let name = Self.plain(app.deletingPathExtension().lastPathComponent)
                days[name] = max(days[name] ?? day, day)
            }
        }
        return days
    }

    static func plain(_ name: String) -> String { String(name.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// The sender's own site, only when it carries the service's name: mail sent by a payment service says nothing about the service's website.
    static func site(_ item: MailItem) -> String? {
        let site = CancelPlan.site(item.sender.split(separator: "@").last.map(String.init) ?? "")
        guard item.store == nil, let label = site.split(separator: ".").first.map({ plain(String($0)) }), label.count >= 3, !WebTask.mailboxes.contains(site) else { return nil }
        let name = plain(item.name)
        return name.contains(label) || name.count >= 3 && label.contains(name) ? site : nil
    }
}

extension MailViewModel {
    public static let lastOpenedKey = "lastOpened"   // off until the user says yes
    static let toldUnusedKey = "toldUnused"   // only the day Sabai last brought it up

    static func asksUnused(_ question: String) -> Bool {
        question.matches(#"\b(hardly|barely|rarely|don'?t|do not|never|not) (even |really |ever )?(us(e|ing)|open|watch(ing)?)\b|\bunused\b"#, .caseInsensitive)
            && question.matches(#"\b(subscriptions?|memberships?|services?|pay(ing)? for)\b"#, .caseInsensitive)
    }

    /// The morning news may come first; a talk the user started is not interrupted.
    public var userSpoke: Bool { entries.contains { $0.role == .user } }

    /// Sabai brings it up by itself after reading the mail: the first time it asks whether it may look, later only when there is something to say, and at most once in 30 days.
    func bringUpUnused() {
        guard phase == .ready, !replying, !userSpoke, !subscriptions(named: "").isEmpty else { return }
        if defaults.object(forKey: Self.lastOpenedKey) == nil { return asksLastOpened = true }
        let told = defaults.object(forKey: Self.toldUnusedKey) as? Date ?? .distantPast
        if defaults.bool(forKey: Self.lastOpenedKey), now().timeIntervalSince(told) >= LastOpened.quietDays * 86400 { lookForUnused(unasked: true) }
    }

    /// Asked in words.
    public func showUnused(_ words: String) {
        guard phase == .ready, !replying, currentOverview != nil else { return }
        entries.append(ChatEntry(role: .user, text: words))
        if defaults.bool(forKey: Self.lastOpenedKey) { lookForUnused() } else { asksLastOpened = true }
    }

    public func allowLastOpened(_ yes: Bool) {
        guard asksLastOpened else { return }
        asksLastOpened = false
        defaults.set(yes, forKey: Self.lastOpenedKey)
        guard yes else { return entries.append(ChatEntry(role: .assistant, text: "Okay, I won't look.")) }
        lookForUnused()
    }

    private func lookForUnused(unasked: Bool = false) {
        let items = subscriptions(named: ""), look = lookUp, started = now(), owner = account
        let targets = items.map { LastOpened.Target(key: $0.subscriptionKey, name: $0.service, site: LastOpened.site($0)) }
        replying = true
        current += 1
        let id = current
        task = Task {
            let found = await Task.detached { look(targets, started) }.value
            guard id == current else { return }
            replying = false
            guard owner == account else { return }
            let answer = unusedAnswer(items, found)
            if answer.attachments.isEmpty, unasked { return }
            entries.append(answer)
            if !answer.attachments.isEmpty { defaults.set(started, forKey: Self.toldUnusedKey) }
        }
    }

    /// "Chrome and your Mac apps": in English, whatever the Mac's language is.
    static func listed(_ names: [String]) -> String {
        let list = ListFormatter()
        list.locale = Locale(identifier: "en_US")
        return list.string(from: names) ?? names.joined(separator: ", ")
    }

    /// Says what was looked at and what cannot be known; whether it is really unused is the user's to say.
    func unusedAnswer(_ items: [MailItem], _ found: LastOpened.Found) -> ChatEntry {
        var quiet: [MailItem] = []
        quietLines = [:]
        for item in items {
            guard case .quiet(let day)? = found.use[item.subscriptionKey] else { continue }
            quiet.append(item)
            quietLines[item.subscriptionKey] = day.map { "last opened \(WatchEvents.shortDay(WatchEvents.iso($0, calendar)))" } ?? "no visit\(LastOpened.site(item).map { " to \($0)" } ?? "") in 30 days"
        }
        let unknown = Set(items.filter { found.use[$0.subscriptionKey] == nil }.map { FollowUp.shown($0.service) }).sorted()
        let looked = "I looked at \(Self.listed(found.places + ["your Mac apps"])), but I can't see your TV, your phone or Safari." + (unknown.isEmpty ? "" : " I can't tell for \(Self.listed(unknown)).")
        guard !quiet.isEmpty else {
            let text = items.isEmpty ? "I found no subscription to check." : found.use.isEmpty ? "I can't tell which ones you use." : "You opened \(found.use.count == 1 ? "the one" : "all \(found.use.count)") I could check in the last 30 days."
            return ChatEntry(role: .assistant, text: items.isEmpty ? text : "\(text) \(looked)")
        }
        let ask = quiet.count == 1 ? "Do you still use \(FollowUp.shown(quiet[0].service))? On this Mac: \(quietLines[quiet[0].subscriptionKey] ?? "")."
            : "Do you still use these? I don't think you opened them on this Mac in the last 30 days. Pick a number and I cancel that one. The others stay as they are."
        return ChatEntry(role: .assistant, text: "\(ask)\n\n\(looked)",
                         attachments: [.items(quiet)], cancels: quiet.count > 1)
    }
}
