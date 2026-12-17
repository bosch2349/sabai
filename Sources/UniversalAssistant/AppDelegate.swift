import AppKit
import AssistantCore
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AssistantModel()
    var statusItem: NSStatusItem!
    var panel: FloatingPanel!
    var bubble: BubblePanel!
    var settingsWindow: NSWindow?
    var mainWindow: NSWindow?
    var cancelWindow: NSWindow?
    var cancelRun: CancelRun? { get { mail.cancelRun } set { mail.cancelRun = newValue } }
    var browseWindow: NSWindow?
    var browseRun: BrowseRun? { get { mail.browseRun } set { mail.browseRun = newValue } }
    let demo = CommandLine.arguments.contains("--demo")
    let notifier = SystemNotifier()
    var watchTimer: Timer?
    var nudger = Nudger()
    var cancelNudge: AnyCancellable?, browseNudge: AnyCancellable?
    lazy var mail = MailViewModel(
        backend: demo ? DemoMailBackend(pinned: CommandLine.arguments.contains("--demo-mismatch") ? "a.rather.long.address.for.the.old.account@long-company-name.example.com" : nil) : GoogleMailBackend(auth: GoogleAuth(openURL: { NSWorkspace.shared.open($0) }, log: { _ in })),
        watch: demo ? nil : MailWatch(dataDir: GoogleConstants.defaultDataDir()),   // demo: synthetic alerts only, nothing real is read
        notifier: demo ? nil : notifier, defaults: AppDefaults.store, watchOff: !demo && PythonWatch.isActive())
    lazy var code = CodeViewModel(backend: demo ? DemoCodeBackend() : ClaudeCodeBackend(), defaults: AppDefaults.store)
    /// Only in the demo, with made-up items in memory. Google has to answer first whether mail text may go through the user's iCloud
    lazy var phone = PhoneLink(store: demo ? MemoryLinkStore(nil) : nil, defaults: AppDefaults.store, first: PhoneLink.samples) { _ in "This was a sample. Nothing was saved." }
    var lastExternalApp: NSRunningApplication?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        panel = FloatingPanel(content: ChatView(model: model, openSettings: { [weak self] in self?.model.settingsTab = .ai; self?.openSettings() }))
        bubble = BubblePanel { [weak self] in self?.toggle() }
        setupStatusItem()
        MainMenu.install(settings: #selector(settingsAction))
        notifier.onOpen = { [weak self] task in task == Self.websiteNote ? self?.showWhereNeeded() : self?.showMainWindow(); task.map { self?.mail.openTask($0) } }
        notifier.start()
        showMainWindow()
        mail.onReset = { [weak self] in Task {
            if self?.demo == false { self?.closeCancel(); self?.closeBrowse(); await WebSignIns.clear() }   // another person's subscriptions may come next
            await self?.phone.turnOff(because: "The Gmail account changed, so the iPhone link was turned off and its items were deleted.")
        } }
        Task { await phone.start() }
        if !demo { Task { await WebSignIns.finishClearing() } }
        mail.memory = model.store
        if #available(macOS 26, *) { mail.openAnswer = { try await SystemOpenChat.answer($0) } }
        mail.start()
        if !demo { scheduleWatch() }
        trackFrontmostApp()
        HotKeys.register(id: 1, keyCode: HotKeys.toggle.key, modifiers: HotKeys.toggle.mods) { [weak self] in self?.toggle() }
        HotKeys.register(id: 2, keyCode: HotKeys.stop.key, modifiers: HotKeys.stop.mods) { [weak self] in self?.model.emergencyStop() }
        model.$settings.map(\.showBubble).removeDuplicates().sink { [weak self] in $0 ? self?.bubble.orderFrontRegardless() : self?.bubble.orderOut(nil) }
            .store(in: &bag)
        model.$stopped.sink { [weak self] in self?.statusItem.button?.title = $0 ? " ⏹" : ""; if $0 { self?.cancelRun?.stop(); self?.browseRun?.stop(); self?.dictation.cancel() }; self?.code.setEmergency($0) }.store(in: &bag)
        mail.$cancelling.dropFirst().sink { [weak self] request in DispatchQueue.main.async { request.map { self?.openCancel($0) } ?? self?.closeCancel() } }.store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            if self?.browseRun != nil, !AppDefaults.store.bool(forKey: MailViewModel.webHelpKey) { self?.closeBrowse() }   // turned off in Settings
        }.store(in: &bag)
        mail.$browsing.dropFirst().sink { [weak self] task in DispatchQueue.main.async { task.map { self?.openBrowse($0) } ?? self?.closeBrowse() } }.store(in: &bag)
        if code.visible { Task { await code.refresh() } }
        let args = CommandLine.arguments
        if let dir = DemoMode.snapshotDir(args) { Snapshots.run(self, dir: dir) }
        else if args.contains("--snapshot") { FileHandle.standardError.write(Data("--snapshot works only together with --demo\n".utf8)) }
        #if DEBUG   // writes window titles, chat and the audit log to a folder: never in a released app
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            SelfTest.run(self, dir: URL(fileURLWithPath: args[i + 1]))
        }
        #endif
    }

    /// Every 30 minutes while Sabai is open, and soon after the Mac wakes. No launchd job, no login item.
    func scheduleWatch() {
        watchTimer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.mail.checkForNew() } }
        RunLoop.main.add(watchTimer!, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { self?.mail.checkForNew() } }
        }
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Sabai")
        let menu = NSMenu()
        menu.addItem(item("Open Sabai", #selector(openMainAction)))
        menu.addItem(item("Open or close chat (\(HotKeys.toggle.label))", #selector(toggleAction)))
        menu.addItem(item("Emergency stop (\(HotKeys.stop.label))", #selector(stopAction)))
        menu.addItem(item("Settings…", #selector(settingsAction)))
        menu.addItem(.separator())
        menu.addItem(item("Quit Sabai", #selector(NSApplication.terminate(_:)), target: NSApp))
        statusItem.menu = menu
    }

    func item(_ title: String, _ sel: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: ""); i.target = target ?? self; return i
    }

    @objc func toggleAction() { toggle() }
    @objc func openMainAction() { showMainWindow() }
    @objc func stopAction() { model.emergencyStop() }
    @objc func settingsAction() { openSettings() }

    /// Remember the last app that was not us, so context and typing target the user's real app.
    func trackFrontmostApp() {
        lastExternalApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.lastExternalApp = app }
        }
    }

    func toggle() {
        if panel.isVisible { panel.orderOut(nil); return }
        let front = NSWorkspace.shared.frontmostApplication
        let target = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? lastExternalApp : front
        model.refreshContext(from: target)
        panel.showNearMouse()
    }

    func applicationDidBecomeActive(_ note: Notification) { nudger.back() }

    func applicationWillTerminate(_ note: Notification) { code.stopAll() }

    /// Nothing running: quit at once. Otherwise end the runs first, for at most about 3.5 seconds.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard code.backend.runningCount > 0 else { return .terminateNow }
        Task { await code.stopAndWait(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWhereNeeded()
        return true
    }

    /// The microphone, off until its button is pressed. Here, so the emergency stop and closing the window turn it off too.
    private(set) lazy var dictation = Dictation(ears: demo ? DemoEars() : MacEars())

    func showMainWindow() {
        if mainWindow == nil {
            let view = MainView(mail: mail, code: code, dictation: dictation, openSettings: { [weak self] in self?.openSettings() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Sabai"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 720, height: 480)
            w.setContentSize(NSSize(width: 960, height: 680))
            if !demo { w.setFrameAutosaveName("SabaiMainWindow") }
            w.center()
            w.addTitlebarAccessoryViewController(sidebarButton())
            mainWindow = w
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: w).sink { [weak self] _ in self?.dictation.cancel() }.store(in: &bag)
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    private func sidebarButton() -> NSTitlebarAccessoryViewController {
        let icon = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Show or hide sidebar")!
        let button = NSButton(image: icon, target: self, action: #selector(toggleMailSidebar))
        button.isBordered = false
        button.toolTip = "Show or hide sidebar (⌃⌘S)"
        button.frame = NSRect(x: 0, y: 0, width: 36, height: 28)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        accessory.view = button
        return accessory
    }

    /// MainView reads the same key, so the window follows and the choice is kept for the next launch.
    @objc func toggleMailSidebar() {
        AppDefaults.store.set(!AppDefaults.store.bool(forKey: "sidebarHidden"), forKey: "sidebarHidden")
    }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model, mail: mail, code: code, phone: phone)))
            w.title = "Sabai settings"; w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
