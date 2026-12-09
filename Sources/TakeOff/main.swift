import AppKit
import Carbon
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = SwitcherController()
    lazy var tap = HotkeyTap(controller: controller)
    let permissions = PermissionState()
    var statusItem: NSStatusItem!
    var onboarding: NSWindow?
    var pollTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.setup()
        buildStatusItem()

        if CommandLine.arguments.contains("--demo") {
            controller.demo()
            return
        }

        Freezer.shared.start()
        IdleMonitor.shared.start()
        Watchdog.launch()

        permissions.tapRunning = AXIsProcessTrusted() && tap.start()
        if permissions.tapRunning { startTracking() } else { showOnboarding() }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    private var tracking = false

    /// Watches focus in every app (true most-recently-used order) and keeps other-Space windows indexed.
    private func startTracking() {
        guard !tracking else { return }
        tracking = true
        let index = WindowIndex.shared
        index.seedFromStackingOrder()
        NSWorkspace.shared.runningApplications.forEach(index.observe)
        index.refresh()

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            index.observe(app)
            index.stampFocusedWindow(of: app.processIdentifier)
        }
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                index.observe(app)
                index.refresh()
            }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            index.forget(app.processIdentifier)
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            Wallpaper.invalidate()
            index.refresh()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Private.setNativeSwitcher(enabled: true)
        Freezer.shared.wakeAll()
        Watchdog.stop()
    }

    private func poll() {
        permissions.refresh()
        if !permissions.tapRunning && permissions.accessibility {
            permissions.tapRunning = tap.start()
            if permissions.tapRunning { startTracking() }
        }
        // Accessibility revoked while running: the tap is dead, so give ⌘Tab back to the system.
        if permissions.tapRunning && !permissions.accessibility {
            tap.stop()
            permissions.tapRunning = false
            showOnboarding()
        }
        // While any app holds Secure Event Input (password fields, Terminal secure keyboard entry)
        // the tap receives no keys, so the system switcher takes over until it is released.
        guard permissions.tapRunning else { return }
        let secure = IsSecureEventInputEnabled()
        // Asserted on every poll: the watchdog re-enables the system switcher when TakeOff stalls,
        // and it must be turned off again once TakeOff recovers.
        Private.setNativeSwitcher(enabled: secure)
        // A watchdog hang restore resumes slept apps behind our back; drop them from the sleeping set.
        Freezer.shared.reconcile()
    }

    // MARK: menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "airplane.departure", accessibilityDescription: "TakeOff")
        image?.isTemplate = true
        statusItem.button?.image = image
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
    }

    /// The idle and sleep entries depend on what is running, so the menu is rebuilt each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }

    private func rebuildMenu() {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()
        let header = NSMenuItem(title: "TakeOff", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(toggle("Window previews", Prefs.previews, #selector(togglePreviews)))
        menu.addItem(toggle("Include apps without windows", Prefs.windowless, #selector(toggleWindowless)))
        menu.addItem(toggle("Match wallpaper", Prefs.matchWallpaper, #selector(toggleWallpaper)))
        menu.addItem(toggle("Show usage stats", Prefs.insights, #selector(toggleInsights)))
        menu.addItem(toggle("Group by app", Prefs.groupByApp, #selector(toggleGroup)))
        menu.addItem(toggle("Launch at login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        menu.addItem(.separator())

        let idleMenu = NSMenu()
        idleMenu.autoenablesItems = false
        for (seconds, title) in [(1800.0, "30 minutes"), (3600, "1 hour"), (7200, "2 hours"), (14400, "4 hours"), (0, "Off")] {
            let item = NSMenuItem(title: title, action: #selector(setIdleThreshold(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = seconds
            item.state = Prefs.idleThreshold == seconds ? .on : .off
            idleMenu.addItem(item)
        }
        let idleItem = NSMenuItem(title: "Mark apps idle after", action: nil, keyEquivalent: "")
        idleItem.submenu = idleMenu
        menu.addItem(idleItem)
        menu.addItem(toggle("Notify about idle apps", Prefs.notifyIdle, #selector(toggleNotifyIdle)))

        let allowMenu = NSMenu()
        allowMenu.autoenablesItems = false
        let allow = Set(Prefs.idleAllow)
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.processIdentifier != getpid() }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        for app in apps {
            let item = NSMenuItem(title: app.localizedName ?? app.bundleIdentifier ?? "App",
                                  action: #selector(toggleIdleAllow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.bundleIdentifier
            item.state = allow.contains(app.bundleIdentifier ?? "") ? .on : .off
            allowMenu.addItem(item)
        }
        let allowItem = NSMenuItem(title: "Never mark idle", action: nil, keyEquivalent: "")
        allowItem.submenu = allowMenu
        menu.addItem(allowItem)

        let wake = NSMenuItem(title: "Wake all", action: #selector(wakeAll), keyEquivalent: "")
        wake.target = self
        wake.isEnabled = !Freezer.shared.sleeping.isEmpty
        menu.addItem(wake)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Permissions…", action: #selector(showOnboarding), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit TakeOff", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func setIdleThreshold(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Double else { return }
        Prefs.idleThreshold = seconds
        rebuildMenu()
    }

    @objc private func toggleNotifyIdle() {
        if Prefs.notifyIdle {
            Prefs.notifyIdle = false
        } else {
            // Permission is requested here, the first time the user asks for notifications.
            Prefs.notifyIdle = true
            IdleMonitor.shared.requestNotifications { granted in
                if !granted { Prefs.notifyIdle = false }
            }
        }
        rebuildMenu()
    }

    @objc private func toggleIdleAllow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var list = Prefs.idleAllow
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        Prefs.idleAllow = list
        rebuildMenu()
    }

    @objc private func wakeAll() {
        Freezer.shared.wakeAll()
        rebuildMenu()
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func togglePreviews() {
        Prefs.previews.toggle()
        if Prefs.previews && !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        rebuildMenu()
    }

    @objc private func toggleWallpaper() {
        Prefs.matchWallpaper.toggle()
        rebuildMenu()
    }

    @objc private func toggleInsights() {
        Prefs.insights.toggle()
        rebuildMenu()
    }

    @objc private func toggleGroup() {
        Prefs.groupByApp.toggle()
        rebuildMenu()
    }

    @objc private func toggleWindowless() {
        Prefs.windowless.toggle()
        rebuildMenu()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Launch at login failed"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        // The menu state is read back from the system, so it shows what actually happened.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        rebuildMenu()
    }

    @objc func showOnboarding() {
        if onboarding == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: OnboardingView(state: permissions))
            window.center()
            onboarding = window
        }
        NSApp.activate()
        onboarding?.makeKeyAndOrderFront(nil)
    }
}

// Helper mode: `TakeOff --watchdog <pid>` watches that process and restores ⌘Tab and sleeping apps if it dies.
// It shows no UI and never reaches the app setup below.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--watchdog",
   let parent = pid_t(CommandLine.arguments[2]) {
    Watchdog.run(parent: parent)
}

// A previous crash can leave the system switcher disabled; restore it until our tap is live.
Private.setNativeSwitcher(enabled: true)

// Restore the system switcher and resume sleeping apps if we are killed rather than quit.
// Dispatch sources run ordinary code on a private queue (not on the main thread, which may be the
// thing that is hung), so the cleanup needs no async-signal-safe tricks. _exit skips atexit work.
private let signalQueue = DispatchQueue(label: "takeoff.signals")
private var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
    source.setEventHandler {
        Private.setNativeSwitcher(enabled: true)
        Freezer.shared.wakeAll()
        Watchdog.stop()
        _exit(0)
    }
    source.resume()
    signalSources.append(source)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
