import AppKit

/// A normal Dock app needs a menu bar: Quit, and Edit so copy and paste work in text fields.
@MainActor
enum MainMenu {
    static func install(settings: Selector) {
        let main = NSMenu()
        main.addItem(submenu("Sabai", [
            item("About Sabai", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(), item("Settings…", settings, key: ",", target: NSApp.delegate),
            .separator(), item("Hide Sabai", #selector(NSApplication.hide(_:)), key: "h"),
            item("Quit Sabai", #selector(NSApplication.terminate(_:)), key: "q"),
        ]))
        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), key: "z"), item("Redo", Selector(("redo:")), key: "Z"), .separator(),
            item("Cut", #selector(NSText.cut(_:)), key: "x"), item("Copy", #selector(NSText.copy(_:)), key: "c"),
            item("Paste", #selector(NSText.paste(_:)), key: "v"), item("Select All", #selector(NSText.selectAll(_:)), key: "a"),
        ]))
        let sidebar = item("Show or Hide Sidebar", #selector(AppDelegate.toggleMailSidebar), key: "s", target: NSApp.delegate)
        sidebar.keyEquivalentModifierMask = [.control, .command]
        main.addItem(submenu("View", [sidebar]))
        let window = submenu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"), item("Close", #selector(NSWindow.performClose(_:)), key: "w")])
        main.addItem(window)
        NSApp.windowsMenu = window.submenu
        NSApp.mainMenu = main
    }

    private static func item(_ title: String, _ action: Selector?, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target
        return i
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }
}
