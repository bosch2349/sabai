import AppKit
import AssistantCore
import SwiftUI
import WebKit

/// `--demo --snapshot <dir>`: the app renders its own main window to PNG (no Screen Recording permission needed),
/// signed out, after connecting, after a short chat, and in dark mode. Writes answers.txt with what the model said.
@MainActor
enum Snapshots {
    static let questions = ["Anything I should deal with today?", "Any mail from Mina?", "Any mail from Netflix?", "How much will I pay if I do nothing?"]

    static func run(_ d: AppDelegate, dir: URL) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            d.showMainWindow()
            guard let window = d.mainWindow else { NSApp.terminate(nil); return }
            window.setContentSize(NSSize(width: 960, height: 680))
            window.appearance = NSAppearance(named: .aqua)
            await settle()
            shot(window, dir, "1-signed-out")
            d.mail.heardHelp = true
            await settle()
            shot(window, dir, "1a-first-talk")
            d.mail.connect()
            await wait { d.mail.currentOverview != nil || d.mail.mismatch != nil }
            if d.mail.mismatch != nil {   // only with --demo-mismatch
                await settle()
                shot(window, dir, "1b-choose-account")
                window.setContentSize(NSSize(width: 720, height: 680))
                await settle()
                shot(window, dir, "1c-choose-account-narrow")
                window.setContentSize(NSSize(width: 960, height: 680))
                d.mail.keepAccount()
                await wait { d.mail.currentOverview != nil }
            }
            await settle()
            shot(window, dir, "2-connected")
            await alerts(window, dir)
            d.mail.ask(.trials)
            await settle()
            shot(window, dir, "2b-choices")
            if let next = d.mail.followUps.first { d.mail.ask(next) }
            await wait { !d.mail.replying }
            await settle()
            shot(window, dir, "2c-choices")
            await tasks(d, window, dir)
            await actions(d, window, dir)
            await code(d, window, dir)
            await chat(d, window, dir)
            let wasHidden = AppDefaults.store.bool(forKey: "sidebarHidden")
            for name in ["4-sidebar-toggled", "4b-sidebar-back"] {   // through the real button
                (window.titlebarAccessoryViewControllers.first?.view as? NSButton)?.performClick(nil)
                await settle()
                shot(window, dir, name)
            }
            assert(AppDefaults.store.bool(forKey: "sidebarHidden") == wasHidden)
            AppDefaults.store.set(true, forKey: "mailsExpanded")
            window.appearance = NSAppearance(named: .darkAqua)
            await settle()
            shot(window, dir, "5-dark")
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 960, height: 1100))
            await settle()
            shot(window, dir, "6-tall")
            AppDefaults.store.removeObject(forKey: "mailsExpanded")
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 720, height: 680))   // the smallest the window can be
            await settle()
            shot(window, dir, "7-narrow")
            window.setContentSize(NSSize(width: 960, height: 680))
            await settings(d, dir)
            write(d, dir)
            NSApp.terminate(nil)
        }
    }

    /// The briefing, the alert and the "Turn on alerts" card, tall enough to show all three, in both looks and at the narrowest width.
    private static func alerts(_ window: NSWindow, _ dir: URL) async {
        for (name, dark, width) in [("8-alerts", false, 960), ("8b-alerts-dark", true, 960), ("8c-alerts-narrow", false, 720), ("8d-alerts-narrow-dark", true, 720)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: CGFloat(width), height: 1100))
            await settle()
            shot(window, dir, name)
        }
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 960, height: 680))
        await settle()
    }

    /// The offer card, the sidebar with two tasks (one to review) and a task screen, each light, dark and at the narrowest width.
    private static func tasks(_ d: AppDelegate, _ window: NSWindow, _ dir: URL) async {
        let mina = FollowUp.sender("Mina", address: "mina@example.com")
        for _ in 0..<2 { d.mail.ask(mina); await wait { !d.mail.replying } }
        await looks(window, dir, "10-offer")
        d.mail.keepOffered(when: .mondays)
        await settle()
        d.mail.openMail()
        d.mail.ask(.trials)
        d.mail.keepOffered(when: .daily)   // the first check lands while Mail is open: a result to review
        d.mail.openMail()
        await settle()
        await looks(window, dir, "11-tree")
        if let first = d.mail.tasks.first { d.mail.openTask(first.id) }
        await settle()
        await looks(window, dir, "12-task")
        d.mail.openMail()
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 960, height: 680))
        await settle()
    }

    /// The permission card, the reply card, the saved state with Undo, and the calendar card with an overlap, each light, dark and narrow.
    private static func actions(_ d: AppDelegate, _ window: NSWindow, _ dir: URL) async {
        d.mail.openMail()
        guard let hit = (try? await d.mail.backend.search("Mina"))?.first else { return }
        d.mail.replyTo(hit)
        await looks(window, dir, "13-permission")
        d.mail.allowActions()
        await wait { d.mail.action?.reply != nil }
        d.mail.chooseReply(.yes)
        await looks(window, dir, "14-reply")
        d.mail.saveDraft()
        await wait { if case .saved? = d.mail.action?.reply?.status { return true }; return false }
        await looks(window, dir, "15-saved")
        d.mail.dismissAction()
        d.mail.addToCalendar(hit)
        await wait { d.mail.action?.event != nil }
        await looks(window, dir, "16-calendar")
        d.mail.dismissAction()
        d.mail.ask(.subscriptions)
        await wait { !d.mail.replying }
        await looks(window, dir, "18b-subscriptions")
        d.mail.send("1")
        await looks(window, dir, "18c-picked")
        d.mail.send("Cancel a subscription")
        await looks(window, dir, "18d-cancel-which")
        await looks(window, dir, "18e-may-i-look")
        d.mail.allowLastOpened(true)
        await wait { !d.mail.replying }
        await looks(window, dir, "18f-hardly-used")
        NotificationCenter.default.post(name: MicButton.pressForDemo, object: nil)
        await looks(window, dir, "25-listening")
        NotificationCenter.default.post(name: MicButton.pressForDemo, object: nil)
        await settle()
        await cancel(d, dir)
        await website(d, dir)
        await buying(d, dir)
        await looks(window, dir, "21d-cancelled-chat")
        for back in d.mail.checkBacks { d.mail.keep(back, in: 7) }
        if let back = d.mail.tasks.last(where: { $0.once != nil }) { d.mail.openTask(back.id) }
        await settle()
        await looks(window, dir, "23-check-back")
        d.mail.openMail()
        let paid = d.mail.currentOverview?.recurringMails ?? []
        for (name, shot) in [("CloudNote", "19-refund"), ("FitBuddy", "20-refund-no-address")] {
            guard let item = paid.first(where: { $0.name == name }) else { continue }
            d.mail.askRefund(item)
            await wait { if case .opening? = d.mail.action { return false }; return true }
            await looks(window, dir, shot)
            d.mail.dismissAction()
        }
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 960, height: 680))
        await settle()
    }

    /// "Cancel CloudNote" on the made-up website: the sign-in, a step on the way, and the end.
    private static func cancel(_ d: AppDelegate, _ dir: URL) async {
        d.mail.send("Cancel CloudNote")
        await wait { !d.mail.replying }
        if d.cancelRun == nil, let item = (d.mail.currentOverview?.recurringMails ?? []).first(where: { $0.name == "CloudNote" }) { d.mail.cancelSubscription(item) }   // the button
        await wait { d.cancelRun?.state == .signIn }
        guard let run = d.cancelRun, let window = d.cancelWindow else { return }
        await webShot(run.webView, window, dir, "21-cancel-sign-in")
        _ = try? await run.webView.evaluateJavaScript("document.getElementById('enter').click()")
        func asks(_ path: String) async { await wait(timeout: 30) { if case .asking = run.state { return run.webView.url?.path == path }; return false } }
        await asks("/plan")
        await webShot(run.webView, window, dir, "21b-cancel-asks")
        try? await Task.sleep(nanoseconds: 800_000_000); run.answer(true)   // the user
        await asks("/last")
        await webShot(run.webView, window, dir, "21b2-cancel-asks-again")
        try? await Task.sleep(nanoseconds: 800_000_000); run.answer(true)
        await wait(timeout: 30) { if case .done = run.state { return true }; return false }
        await webShot(run.webView, window, dir, "21c-cancel-done")
        window.close()
    }

    /// "Return the blue running shoes" at the made-up shop, with the Mac's built-in AI: the address, the question before sending, and the end.
    private static func website(_ d: AppDelegate, _ dir: URL) async {
        AppDefaults.store.set(true, forKey: MailViewModel.webHelpKey)
        defer { AppDefaults.store.removeObject(forKey: MailViewModel.webHelpKey) }
        d.mail.send("Return the blue running shoes. They are too small. I want the money back on my card.")
        await wait { !d.mail.replying }
        if let main = d.mainWindow { await settle(); shot(main, dir, "22-website-address") }
        guard case .websites(let places)? = d.mail.entries.last?.attachments.first, let place = places.first else { return }
        d.mail.openWebsite(place)
        await wait(timeout: 90) {
            guard case .asking(let reply)? = d.browseRun?.state else { return false }
            if reply.say.contains("Submit") { return true }
            d.browseRun?.answer(true)   // "Return this item" is asked about too
            return false
        }
        guard let run = d.browseRun, let window = d.browseWindow else { return }
        await webShot(run.webView, window, dir, "22b-website-asking")
        if let main = d.mainWindow { await settle(); await looks(main, dir, "24-chat-asking") }
        run.answer(true)
        await wait(timeout: 30) { if case .finished = run.state { return true }; return false }
        await webShot(run.webView, window, dir, "22c-website-done")
        window.close()
    }

    /// Claude is not asked in the demo: these answers are made up. Its question, and the question before paying.
    private struct MadeUpShopper: BrowseBrain {
        var mayPay: Bool { true }
        func choose(_ prompt: String, among choices: [String]) async throws -> String { "" }
        func write(_ prompt: String) async throws -> String { "" }
        func decide(_ now: BrowseRequest) async throws -> BrowsePick? {
            guard now.told != nil, now.told?.isEmpty == false else { return .init(.ask, text: "Which day should the flowers arrive, Thursday or Friday?") }
            return now.page.items.first { $0.kind == "submit" }.map { .init(.press, item: $0.index) }
        }
    }
    private static func buying(_ d: AppDelegate, _ dir: URL) async {
        let pay = "<main><h1>Your order</h1><p>White tulips, to Mina</p><p>Subtotal $32.00</p><p>Order total $38.50</p><form action=/done><button>Place order</button></form></main>"
        guard let main = d.mainWindow, let start = URL(string: "https://tulipshop.example.com/"),
              let run = BrowseRun(task: "Send white tulips to Mina", start: start, brain: MadeUpShopper(), demoPages: ["/": pay]) else { return }
        AppDefaults.store.set(true, forKey: MailViewModel.webHelpKey)
        defer { AppDefaults.store.removeObject(forKey: MailViewModel.webHelpKey) }
        await settle()   // the website before this one is still closing
        run.onAnswer = { d.mail.websiteAnswered($0, $1) }
        d.mail.browseRun = run; run.begin()
        await wait(timeout: 20) { if case .question = run.state { return true }; return false }
        await settle(); await looks(main, dir, "25-chat-website-question")
        d.mail.send("Friday")
        await wait(timeout: 20) { if case .asking = run.state { return true }; return false }
        await settle(); await looks(main, dir, "25b-chat-paying")
        run.answer(false); d.mail.browseRun = nil
        d.mail.send("I'm moving on December 29")
        await wait { !d.mail.replying }
        await settle(); await looks(main, dir, "26-chat-moving")
    }

    /// A web page is drawn by another process, so its own picture is laid over it.
    private static func webShot(_ webView: WKWebView, _ window: NSWindow, _ dir: URL, _ name: String) async {
        guard let image = try? await webView.takeSnapshot(configuration: nil) else { return }
        let cover = NSImageView(image: image)
        cover.frame = webView.bounds
        webView.addSubview(cover)
        shot(window, dir, name)
        cover.removeFromSuperview()
    }

    /// Code on with made-up conversations: the sent request, the question with buttons, a conversation open elsewhere, and a room. Then Code is turned off again.
    private static func code(_ d: AppDelegate, _ window: NSWindow, _ dir: URL) async {
        d.code.setEnabled(true)
        await wait { !d.code.rooms.isEmpty }
        d.mail.selection = .code
        d.code.ask("Finish the login fix from yesterday")
        await wait { d.code.runs[d.code.rooms[0].id]?.phase == .done }
        d.code.ask("something in sabai-app")
        await settle()
        await looks(window, dir, "17-code")
        d.mail.selection = .room(d.code.rooms[1].id)
        d.code.send("Go on", to: d.code.rooms[1])
        await wait { d.code.runs[d.code.rooms[1].id]?.phase == .elsewhere }
        await looks(window, dir, "18-room-elsewhere")
        d.code.setEnabled(false)
        d.mail.openMail()
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 960, height: 680))
        await settle()
    }

    private static func looks(_ window: NSWindow, _ dir: URL, _ name: String) async {
        for (suffix, dark, width) in [("", false, 960), ("-dark", true, 960), ("-narrow", false, 720)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: CGFloat(width), height: 800))
            await settle()
            shot(window, dir, name + suffix)
        }
    }

    /// The Alerts tab on its own, with one sender turned off.
    private static func settings(_ d: AppDelegate, _ dir: URL) async {
        d.mail.mute("streambox.example.com")
        let window = NSWindow(contentViewController: NSHostingController(rootView: AlertsTab(mail: d.mail).padding().frame(width: 680, height: 300)))
        window.makeKeyAndOrderFront(nil)
        for (name, dark) in [("9-settings-alerts", false), ("9b-settings-alerts-dark", true)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await settle()
            shot(window, dir, name)
        }
        window.close()
        await allTabs(d, dir)
        await gmailTab(d, dir)
        await phoneTab(d, dir)
        AppDefaults.store.set(true, forKey: MailViewModel.webHelpKey); AppDefaults.store.set(true, forKey: MailViewModel.webClaudeKey)
        defer { [MailViewModel.webHelpKey, MailViewModel.webClaudeKey].forEach(AppDefaults.store.removeObject) }
        for dark in [false, true] {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PrivacyTab(model: d.model).padding().frame(width: 720, height: 620)))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.makeKeyAndOrderFront(nil)
            await settle()
            shot(window, dir, dark ? "9i-settings-privacy-dark" : "9i-settings-privacy")
            window.close()
        }
    }

    /// Every settings tab as the real window shows it, and the pages inside.
    private static func allTabs(_ d: AppDelegate, _ dir: URL) async {
        d.openSettings()
        guard let window = d.settingsWindow else { return }
        for (tab, name) in [(SettingsTab.gmail, "gmail"), (.alerts, "alerts"), (.ai, "ai"), (.privacy, "privacy"), (.advanced, "advanced")] {
            d.model.settingsTab = tab
            await settle()
            shot(window, dir, "9j-settings-tab-" + name)
        }
        window.close()
        await page(AITab(model: d.model, page: .memory), dir, "9k-settings-page-memory")
        await page(AITab(model: d.model, page: .usage), dir, "9k-settings-page-usage")
        await page(PrivacySettingsTab(model: d.model, page: .permissions), dir, "9k-settings-page-permissions")
        await page(AdvancedTab(model: d.model, code: d.code, page: .tools), dir, "9k-settings-page-tools")
        await page(AdvancedTab(model: d.model, code: d.code, page: .code), dir, "9k-settings-page-code")
    }

    private static func page(_ view: some View, _ dir: URL, _ name: String) async {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view.padding().frame(width: 680, height: 480)))
        window.makeKeyAndOrderFront(nil)
        await settle()
        shot(window, dir, name)
        window.close()
    }

    /// The iPhone tab: off, the agreement, on, and off again.
    private static func phoneTab(_ d: AppDelegate, _ dir: URL) async {
        func shots(_ name: String, asking: Bool = false) async {
            for (suffix, dark) in [("", false), ("-dark", true)] {
                let window = NSWindow(contentViewController: NSHostingController(rootView: PhoneTab(phone: d.phone, asking: asking).padding().frame(width: 680, height: 420)))
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.makeKeyAndOrderFront(nil)
                await settle()
                shot(window, dir, name + suffix)
                window.close()
            }
        }
        await shots("9e-settings-phone")
        await shots("9f-settings-phone-agreement", asking: true)
        await d.phone.turnOn()
        await shots("9g-settings-phone-on")
        await d.phone.turnOff()
        await shots("9h-settings-phone-off-again")
    }

    /// The Gmail tab, and the same tab with its confirmation open.
    private static func gmailTab(_ d: AppDelegate, _ dir: URL) async {
        for (name, asking) in [("9c-settings-gmail", false), ("9d-settings-gmail-confirm", true)] {
            for (suffix, dark) in [("", false), ("-dark", true)] {
                let view = GmailTab(mail: d.mail, showDisconnect: true, asking: asking).padding().frame(width: suffix.isEmpty ? 680 : 680, height: 300)
                let window = NSWindow(contentViewController: NSHostingController(rootView: view))
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.makeKeyAndOrderFront(nil)
                await settle()
                shot(window, dir, name + suffix)
                window.close()
            }
        }
    }

    private static func chat(_ d: AppDelegate, _ window: NSWindow, _ dir: URL) async {
        for (i, question) in questions.enumerated() {
            d.mail.send(question)
            await wait { !d.mail.replying }
            await settle()
            shot(window, dir, "3-chat-\(i + 1)")
        }
        for (i, text) in ["Remember that I only take meetings in the afternoon", "Does the meeting with Mina suit me?", "What do you remember?", "Hi", "Thanks!", "Forget the afternoon meetings"].enumerated() {
            d.mail.send(text)
            await wait { !d.mail.replying }
            await settle()
            shot(window, dir, "3m-memory-\(i + 1)")
        }
        window.appearance = NSAppearance(named: .darkAqua); await settle(); shot(window, dir, "3m-memory-dark")
        window.appearance = NSAppearance(named: .aqua)
    }

    private static func write(_ d: AppDelegate, _ dir: URL) {
        var lines = ["chatNotice: \(d.mail.chatNotice ?? "none")", "chatError: \(d.mail.chatError ?? "none")"]
        for e in d.mail.entries { lines.append("\(e.role == .user ? "USER" : "SABAI"): \(e.text)  [attachments: \(e.attachments.count)]") }
        let file = dir.appendingPathComponent("answers.txt")
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        chmod(file.path, 0o600)
    }

    private static func shot(_ window: NSWindow, _ dir: URL, _ name: String) {
        let file = dir.appendingPathComponent("\(name).png")
        SelfTest.render(window, to: file)
        chmod(file.path, 0o600)
    }

    private static func settle() async { try? await Task.sleep(nanoseconds: 700_000_000) }

    private static func wait(timeout: Double = 180, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
}
