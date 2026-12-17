import Foundation

/// New-mail alerts and the morning briefing on the Mail screen. Everything shown is made by code.
extension MailViewModel {
    public static let notificationsBlocked = "macOS is not letting Sabai send notifications. Open System Settings, choose Notifications, then Sabai, and allow them. After that, turn alerts on again."
    public static let notificationsUnavailable = "Alerts need the Sabai app. They are not available when Sabai runs outside it."

    public var canAlert: Bool { !watchOff && (backend.isDemo || notifier?.available == true) }
    public var showAlertsPrompt: Bool { phase == .ready && canAlert && !alertsOn && !alertsPromptDismissed }

    /// Only this call (from a click) shows the macOS permission prompt. The demo never asks.
    public func setAlerts(_ on: Bool) async {
        alertsNotice = nil
        if on, !backend.isDemo {
            guard let notifier, notifier.available else { alertsNotice = Self.notificationsUnavailable; return }
            guard await notifier.requestPermission() else { alertsNotice = Self.notificationsBlocked; return }
        }
        alertsOn = on
        defaults.set(on, forKey: "alertsOn")
    }

    public func dismissAlertsPrompt() {
        alertsPromptDismissed = true
        defaults.set(true, forKey: "alertsPromptDismissed")
    }

    // MARK: checking

    /// One check for new mail, if signed in and none is running. Quiet on failure; a sign-in that ended returns to the Connect card.
    public func checkForNew() {
        runDueTasks()   // separate from the alert checks: they run even when the Python watch alerts
        guard phase == .ready, let started = account, !watchOff, !checking else { return }
        if backend.isDemo {
            guard !demoWatchShown, let demo = backend.demoWatch(now: now()) else { return }
            demoWatchShown = true
            return append(demo)
        }
        guard let watch else { return }
        checking = true
        let mailbox = backend.bound(to: started), seed = overview?.items   // trials start the reminders; payments tell which companies the user knows
        Task {
            defer { checking = false }
            guard let outcome = try? await watch.check(account: started, mailbox: { try await mailbox.watchMailbox() }, now: now(), seed: seed),
                  account == started else { return }
            if outcome.signInEnded { return fail(MailError("", kind: .noSavedLogin), back: .signedOut) }
            append(outcome)
            await notify(outcome)
        }
    }

    /// A trial in both the briefing and an alert is shown once, in the briefing, with its mail row and stop action.
    func append(_ outcome: WatchOutcome) {
        var new: [ChatEntry] = outcome.notice.map { [ChatEntry(role: .assistant, text: $0)] } ?? []
        var alerts = outcome.alerts
        if let brief = outcome.briefing {
            let same = alerts.filter { brief.text.contains($0.text) }
            alerts.removeAll { alert in same.contains { $0.key == alert.key } }
            let rows = same.compactMap(\.hit).filter { hit in !brief.mails.contains { Self.sameMail($0, hit) } } + brief.mails
            new.append(ChatEntry(role: .assistant, text: brief.text, attachments: rows.isEmpty ? [] : [.mails(rows)], muteDomains: same.compactMap(Self.mutable)))
        }
        for alert in alerts {
            new.append(ChatEntry(role: .assistant, text: alert.text, attachments: alert.hit.map { [.mails([$0])] } ?? [], muteDomains: Self.mutable(alert).map { [$0] } ?? []))
        }
        addEntries(new)
    }

    /// The money scan's rows carry no Gmail id, so one mail found twice is known by its sender, subject and time.
    private static func sameMail(_ a: MailHit, _ b: MailHit) -> Bool {
        a.address.lowercased() == b.address.lowercased() && a.subject == b.subject && abs(a.date.timeIntervalSince(b.date)) < 600
    }

    private static func mutable(_ alert: WatchAlert) -> String? { alert.domain.flatMap { WatchDomain.normalized($0) == nil ? nil : $0 } }

    /// Something that arrives while an answer is pending goes after the answer, never between the question and it.
    func addEntries(_ new: [ChatEntry]) {
        if replying { later += new } else { entries += new }
    }

    /// Mac notifications only when the user turned them on; the briefing's carries counts only.
    private func notify(_ outcome: WatchOutcome) async {
        guard alertsOn, let notifier else { return }
        if let brief = outcome.briefing { await notifier.post(brief.summary) }
        if !outcome.alerts.isEmpty { await notifier.post(WatchAlert.notificationText(outcome.alerts)) }
    }

    // MARK: muted senders

    func refreshMuted() {
        if let watch, let account { mutedDomains = watch.muted(account: account) }
    }

    public func mute(_ domain: String) {
        alertsNotice = nil
        do {
            if let watch, let account { try watch.mute(domain, account: account); refreshMuted() }
            else if WatchDomain.normalized(domain) == nil { throw MailError("Alerts from a shared mail address such as gmail.com cannot be turned off, because many people use it.") }
            else if !mutedDomains.contains(domain) { mutedDomains.append(domain) }   // demo: kept in memory only
        } catch { alertsNotice = (error as? MailError)?.message ?? "Could not turn off those alerts." }
    }

    public func unmute(_ domain: String) {
        alertsNotice = nil
        if let watch, let account { try? watch.unmute(domain, account: account); refreshMuted() } else { mutedDomains.removeAll { $0 == domain } }
    }
}
