import AppKit
import ApplicationServices
import ScreenCaptureKit
import Darwin

// MARK: - Private symbols, resolved at runtime so a missing symbol degrades instead of crashing.

enum Private {
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias SetHotKeyFn = @convention(c) (Int32, Bool) -> Int32
    private typealias RemoteTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias GetPSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func sym<T>(_ name: String, _ type: T.Type) -> T? {
        guard let p = dlsym(rtldDefault, name) ?? (skyLight.flatMap { dlsym($0, name) }) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    private static let getWindow = sym("_AXUIElementGetWindow", GetWindowFn.self)
    private static let setHotKey = sym("CGSSetSymbolicHotKeyEnabled", SetHotKeyFn.self)
    private static let remoteToken = sym("_AXUIElementCreateWithRemoteToken", RemoteTokenFn.self)
    private static let getPSN = sym("GetProcessForPID", GetPSNFn.self)
    private static let setFront = sym("_SLPSSetFrontProcessWithOptions", SetFrontFn.self)
    private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32
    private static let postEvent = sym("SLPSPostEventRecordTo", PostEventFn.self)
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let mainConnection = sym("SLSMainConnectionID", ConnFn.self)
    private static let copySpaces = sym("SLSCopySpacesForWindows", SpacesFn.self)

    /// Logs each missing private symbol once, so a degraded switcher leaves a trace in the system log.
    private static let audit: Void = {
        let missing = [("_AXUIElementGetWindow", getWindow != nil), ("CGSSetSymbolicHotKeyEnabled", setHotKey != nil),
                       ("_AXUIElementCreateWithRemoteToken", remoteToken != nil), ("GetProcessForPID", getPSN != nil),
                       ("_SLPSSetFrontProcessWithOptions", setFront != nil), ("SLPSPostEventRecordTo", postEvent != nil),
                       ("SLSMainConnectionID", mainConnection != nil), ("SLSCopySpacesForWindows", copySpaces != nil)]
            .filter { !$0.1 }.map(\.0)
        if !missing.isEmpty { NSLog("TakeOff: private symbols missing, features degraded: %@", missing.joined(separator: ", ")) }
    }()

    /// Of `ids`, the windows that belong to at least one Space. A window an app closed but kept
    /// alive (ordered out for reuse) still exists in the window server, yet sits on no Space.
    /// If the private call is unavailable every id is kept, which is the pre-1.2.1 behavior.
    static func onSomeSpace(_ ids: Set<CGWindowID>) -> Set<CGWindowID> {
        guard let mainConnection, let copySpaces else { return ids }
        let cid = mainConnection()
        return ids.filter { id in
            let spaces = copySpaces(cid, 7, [id] as CFArray)?.takeRetainedValue() as? [Any] ?? []
            return !spaces.isEmpty
        }
    }

    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        _ = audit
        guard let fn = getWindow else { return nil }
        var id: CGWindowID = 0
        guard fn(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// Symbolic hotkeys 1 and 2 are the system Cmd+Tab and Cmd+Shift+Tab.
    static func setNativeSwitcher(enabled: Bool) {
        _ = audit
        guard let fn = setHotKey else { return }
        _ = fn(1, enabled)
        _ = fn(2, enabled)
    }

    /// An AX element for an arbitrary element id inside `pid`. The standard AX window list only
    /// covers the current Space, so windows on other desktops and in full-screen Spaces are found
    /// by walking element ids with this.
    static func remoteElement(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        guard let fn = remoteToken else { return nil }
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: pid, toByteOffset: 0, as: pid_t.self)
            raw.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            raw.storeBytes(of: Int32(0x636f636f), toByteOffset: 8, as: Int32.self)
            raw.storeBytes(of: elementID, toByteOffset: 12, as: UInt64.self)
        }
        return fn(token as CFData)?.takeRetainedValue()
    }

    /// False when the SkyLight fronting symbols are missing; callers then fall back to Accessibility.
    static var canFrontWindow: Bool { getPSN != nil && setFront != nil }

    /// Brings one specific window (and its Space) to the front.
    static func setFrontWindow(pid: pid_t, windowID: CGWindowID) {
        guard let getPSN, let setFront else { return }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return }
        _ = setFront(&psn, windowID, 0x200) // kCPSUserGenerated
        makeKeyWindow(&psn, windowID)
    }

    /// Fronts an app that has no window to target (window id 0).
    static func setFrontProcess(pid: pid_t) {
        guard let getPSN, let setFront else { return }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return }
        _ = setFront(&psn, 0, 0x200)
    }

    /// Fronting a window does not make it the key window, so keystrokes would still go nowhere until
    /// a click. Two synthetic window-server events (the technique AltTab uses) hand it key status.
    private static func makeKeyWindow(_ psn: inout ProcessSerialNumber, _ windowID: CGWindowID) {
        guard let postEvent else { return }
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID) { for (i, b) in $0.enumerated() { bytes[0x3c + i] = b } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        for kind: UInt8 in [0x01, 0x02] {
            bytes[0x08] = kind
            _ = postEvent(&psn, &bytes)
        }
    }
}

// MARK: - Preferences

enum Prefs {
    private static let d = UserDefaults.standard
    static var previews: Bool {
        get { d.object(forKey: "previews") == nil ? true : d.bool(forKey: "previews") }
        set { d.set(newValue, forKey: "previews") }
    }
    static var windowless: Bool {
        get { d.object(forKey: "windowless") == nil ? true : d.bool(forKey: "windowless") }
        set { d.set(newValue, forKey: "windowless") }
    }
    static var matchWallpaper: Bool {
        get { d.object(forKey: "matchWallpaper") == nil ? true : d.bool(forKey: "matchWallpaper") }
        set { d.set(newValue, forKey: "matchWallpaper") }
    }
    static var insights: Bool {
        get { d.object(forKey: "insights") == nil ? true : d.bool(forKey: "insights") }
        set { d.set(newValue, forKey: "insights") }
    }
    static var groupByApp: Bool {
        get { d.bool(forKey: "groupByApp") }
        set { d.set(newValue, forKey: "groupByApp") }
    }
    /// Seconds an app must be inactive to count as idle; 0 turns idle detection off.
    static var idleThreshold: TimeInterval {
        get { d.object(forKey: "idleThreshold") == nil ? 7200 : d.double(forKey: "idleThreshold") }
        set { d.set(newValue, forKey: "idleThreshold") }
    }
    static var notifyIdle: Bool {
        get { d.bool(forKey: "notifyIdle") }
        set { d.set(newValue, forKey: "notifyIdle") }
    }
    /// Bundle ids that are never marked idle.
    static var idleAllow: [String] {
        get { d.stringArray(forKey: "idleAllow") ?? [] }
        set { d.set(newValue, forKey: "idleAllow") }
    }
}

// MARK: - AX helpers

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func isUserWindow(_ el: AXUIElement) -> Bool {
        let subrole = attr(el, kAXSubroleAttribute) as? String
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

// MARK: - Window index: cross-Space discovery and most-recently-used order

final class WindowIndex {
    static let shared = WindowIndex()

    /// When each window last had focus. Main thread only.
    private(set) var lastUsed: [CGWindowID: TimeInterval] = [:]

    private let queue = DispatchQueue(label: "takeoff.index", qos: .userInitiated)
    private let lock = NSLock()
    private var remote: [CGWindowID: (pid: pid_t, element: AXUIElement)] = [:]
    private var attempted: Set<CGWindowID> = []
    private var observers: [pid_t: AXObserver] = [:]
    private var refreshing = false
    /// A refresh requested while one is in flight runs once more when it ends.
    private var refreshQueued = false
    private var queuedCompletion: (() -> Void)?

    // MARK: recency

    func stamp(_ id: CGWindowID) { lastUsed[id] = Date().timeIntervalSinceReferenceDate }

    func stampFocusedWindow(of pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        if let w = AX.element(app, kAXFocusedWindowAttribute), let id = Private.windowID(w) { stamp(id) }
    }

    /// First run: order current-desktop windows by stacking so the list is right before any focus events.
    func seedFromStackingOrder() {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let now = Date().timeIntervalSinceReferenceDate
        for (i, w) in info.enumerated().reversed() where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let n = w[kCGWindowNumber as String] as? Int, lastUsed[CGWindowID(n)] == nil {
                lastUsed[CGWindowID(n)] = now - Double(i) * 0.001
            }
        }
    }

    // MARK: focus observers (one per app)

    func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid(), observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, focusCallback, &observer) == .success, let observer else { return }
        let appEl = AXUIElementCreateApplication(pid)
        for note in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                     kAXWindowCreatedNotification] {
            AXObserverAddNotification(observer, appEl, note as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    func forget(_ pid: pid_t) {
        if let o = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
        }
    }

    // MARK: other-Space windows

    func remoteWindows(for pid: pid_t, existing: Set<CGWindowID>) -> [(CGWindowID, AXUIElement)] {
        lock.lock(); defer { lock.unlock() }
        return remote.filter { $0.value.pid == pid && existing.contains($0.key) }.map { ($0.key, $0.value.element) }
    }

    /// Resolves AX elements for every app window not yet known, in the background.
    func refresh(completion: (() -> Void)? = nil) {
        guard !refreshing else {
            refreshQueued = true
            if let completion { queuedCompletion = completion }
            return
        }
        refreshing = true
        // A stopped process cannot answer Accessibility, so sleeping apps are left out.
        let asleep = Freezer.shared.sleeping
        let regular = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid()
                && !asleep.contains($0.processIdentifier) }
            .map(\.processIdentifier))
        queue.async { [self] in
            let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            var wanted: [pid_t: Set<CGWindowID>] = [:]
            var alive: Set<CGWindowID> = []
            for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
                guard let n = w[kCGWindowNumber as String] as? Int,
                      let pid = w[kCGWindowOwnerPID as String] as? pid_t, regular.contains(pid) else { continue }
                let id = CGWindowID(n)
                alive.insert(id)
                let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
                guard (b["Width"] ?? 0) > 60, (b["Height"] ?? 0) > 60 else { continue }
                lock.lock()
                let known = remote[id] != nil || attempted.contains(id)
                lock.unlock()
                if !known { wanted[pid, default: []].insert(id) }
            }
            // Closed-but-retained windows are on no Space: never resolve or keep them.
            alive = Private.onSomeSpace(alive)
            wanted = wanted.compactMapValues { ids in
                let kept = ids.intersection(alive)
                return kept.isEmpty ? nil : kept
            }

            var foundAny = false
            for (pid, ids) in wanted {
                let found = bruteForce(pid: pid, wanted: ids)
                if !found.isEmpty { foundAny = true }
                lock.lock()
                for (id, el) in found { remote[id] = (pid, el) }
                attempted.formUnion(ids)
                lock.unlock()
            }

            lock.lock()
            remote = remote.filter { alive.contains($0.key) }
            attempted.formIntersection(alive)
            lock.unlock()

            DispatchQueue.main.async {
                self.refreshing = false
                // Forget closed windows so focus history and preview images do not grow forever.
                self.lastUsed = self.lastUsed.filter { alive.contains($0.key) }
                Thumbnails.cache = Thumbnails.cache.filter { alive.contains($0.key) }
                // Only worth re-listing when windows on other Spaces were newly found.
                if foundAny { completion?() }
                if self.refreshQueued {
                    self.refreshQueued = false
                    let next = self.queuedCompletion
                    self.queuedCompletion = nil
                    self.refresh(completion: next)
                }
            }
        }
    }

    private func bruteForce(pid: pid_t, wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        var found: [CGWindowID: AXUIElement] = [:]
        var timeouts = 0
        for elementID: UInt64 in 0..<1000 {
            guard let el = Private.remoteElement(pid: pid, elementID: elementID) else { continue }
            AXUIElementSetMessagingTimeout(el, 0.05)
            // An unresponsive app answers every probe with a timeout: give up on it for this pass.
            var role: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role) == .cannotComplete {
                timeouts += 1
                if timeouts >= 2 { break }
                continue
            }
            timeouts = 0
            guard let id = Private.windowID(el), wanted.contains(id), AX.isUserWindow(el) else { continue }
            found[id] = el
            if found.count == wanted.count { break }
        }
        return found
    }
}

private func focusCallback(_ observer: AXObserver, _ element: AXUIElement, _ note: CFString,
                           _ refcon: UnsafeMutableRawPointer?) {
    // Only the frontmost app's changes count as use; a background app opening a window must not jump the order.
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success,
          pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
    var target = element
    // A window created while its app is already active (Cmd+N) gets no focus event, so stamp it here.
    if CFEqual(note, kAXMainWindowChangedNotification as CFString), let w = AX.element(element, kAXMainWindowAttribute) {
        target = w
    }
    if let id = Private.windowID(target) { WindowIndex.shared.stamp(id) }
}

// MARK: - Window model

struct WindowItem: Identifiable {
    let id: String
    let windowID: CGWindowID?
    let title: String
    let appName: String
    let pid: pid_t
    let icon: NSImage
    let axWindow: AXUIElement?
    let isMinimized: Bool
    let isHidden: Bool
    let isFullScreen: Bool

    var displayTitle: String { title.isEmpty ? appName : title }
}

enum WindowService {
    /// Windows each app had when last listed, kept so a sleeping app can still be shown.
    /// Touched only by `list`, which runs on one serial queue.
    private static var lastListing: [pid_t: [WindowItem]] = [:]
    /// When an app last failed to answer for its window list; it is skipped for a few seconds so one
    /// hung app does not add its timeout to every Cmd+Tab. Same single-queue access as `lastListing`.
    private static var unresponsive: [pid_t: Date] = [:]

    /// Every user window of every regular app, on every Space, most recently used first.
    static func list(includeWindowless: Bool, recency: [CGWindowID: TimeInterval]) -> [WindowItem] {
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var zOrder: [CGWindowID: Int] = [:]
        for (i, w) in info.enumerated() where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let n = w[kCGWindowNumber as String] as? Int { zOrder[CGWindowID(n)] = i }
        }
        // Only windows on a Space: an app's closed-but-retained window must not reappear via the
        // other-Space lookup.
        let alive = Private.onSomeSpace(Set(zOrder.keys))

        let me = getpid()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // (group, recency, z, seq): group 0 normal, 1 hidden, 2 minimized, 3 windowless.
        var ranked: [(group: Int, recent: Double, z: Int, seq: Int, item: WindowItem)] = []
        var seq = 0
        var livePIDs: Set<pid_t> = []

        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != me && !app.isTerminated {
            let pid = app.processIdentifier
            livePIDs.insert(pid)
            let name = app.localizedName ?? "App"
            let icon = app.icon ?? NSWorkspace.shared.icon(for: .application)
            // A stopped app cannot answer Accessibility (the call would block), so it keeps its last listing.
            var appItems: [WindowItem]
            if Freezer.shared.isSleeping(pid) || (unresponsive[pid].map { -$0.timeIntervalSinceNow < 5 } ?? false) {
                appItems = lastListing[pid] ?? []
            } else {
                appItems = []
                let appEl = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appEl, 0.12)

                var elements: [(CGWindowID?, AXUIElement)] = []
                var seen: Set<CGWindowID> = []
                var windowsRef: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef)
                if status == .cannotComplete { unresponsive[pid] = Date() } else { unresponsive[pid] = nil }
                for w in windowsRef as? [AXUIElement] ?? [] where AX.isUserWindow(w) {
                    let id = Private.windowID(w)
                    if let id { seen.insert(id) }
                    elements.append((id, w))
                }
                for (id, el) in WindowIndex.shared.remoteWindows(for: pid, existing: alive) where !seen.contains(id) {
                    elements.append((id, el))
                }

                for (wid, w) in elements {
                    AXUIElementSetMessagingTimeout(w, 0.12)
                    let title = AX.attr(w, kAXTitleAttribute) as? String ?? ""
                    let minimized = AX.attr(w, kAXMinimizedAttribute) as? Bool ?? false
                    let fullScreen = AX.attr(w, "AXFullScreen") as? Bool ?? false
                    appItems.append(WindowItem(
                        id: wid.map { "w\($0)" } ?? "p\(pid)-\(appItems.count)",
                        windowID: wid, title: title, appName: name, pid: pid, icon: icon, axWindow: w,
                        isMinimized: minimized, isHidden: app.isHidden, isFullScreen: fullScreen))
                }
                lastListing[pid] = appItems
            }

            for item in appItems {
                let group = item.isMinimized ? 2 : (app.isHidden ? 1 : 0)
                let wid = item.windowID
                ranked.append((group, wid.flatMap { recency[$0] } ?? 0, wid.flatMap { zOrder[$0] } ?? 99_999, seq, item))
                seq += 1
            }

            if appItems.isEmpty && includeWindowless {
                let item = WindowItem(
                    id: "p\(pid)", windowID: nil, title: "", appName: name, pid: pid, icon: icon, axWindow: nil,
                    isMinimized: false, isHidden: app.isHidden, isFullScreen: false)
                ranked.append((pid == frontPID ? -1 : 3, 0, 99_999, seq, item))
                seq += 1
            }
        }
        lastListing = lastListing.filter { livePIDs.contains($0.key) }
        unresponsive = unresponsive.filter { livePIDs.contains($0.key) }

        return ranked.sorted { a, b in
            if a.group != b.group { return a.group < b.group }
            if a.recent != b.recent { return a.recent > b.recent }
            if a.z != b.z { return a.z < b.z }
            return a.seq < b.seq
        }.map(\.item)
    }

    /// Serial queue for the Accessibility half of `focus`, so it never waits behind a window listing.
    private static let focusQueue = DispatchQueue(label: "takeoff.focus", qos: .userInteractive)
    /// Bumped on every `focus` call (main thread only); a delayed re-assert for an older call is dropped.
    private static var focusGeneration = 0

    /// Call on the main thread. The part that grants key focus (SkyLight, no Accessibility) runs
    /// here and fast; every Accessibility call runs on `focusQueue`, so a hung app cannot stall the event tap.
    static func focus(_ item: WindowItem) {
        let queue = focusQueue
        focusGeneration += 1
        let generation = focusGeneration
        guard let app = NSRunningApplication(processIdentifier: item.pid) else { return }
        // A stopped app cannot answer Accessibility, so it wakes before any AX call below.
        let wasAsleep = Freezer.shared.wake(item.pid)
        if app.isHidden { app.unhide() }
        let pid = item.pid
        let wid = item.windowID
        if let wid { WindowIndex.shared.stamp(wid) }

        // Order is AltTab's: setFront, then makeKeyWindow (both inside setFrontWindow), then AXRaise.
        // A minimized window is restored first (an AX call), so it fronts from the queue instead.
        // Without the SkyLight symbols a window target is fronted the way an app-only target is: over AX.
        let viaAX = wid == nil || !Private.canFrontWindow
        if let wid, !item.isMinimized, !viaAX {
            Private.setFrontWindow(pid: pid, windowID: wid)
        } else if wid == nil {
            Private.setFrontProcess(pid: pid)
        }

        func raise() {
            guard let w = item.axWindow else { return }
            AXUIElementSetMessagingTimeout(w, 0.15)
            // kAXMain is set only for targets without a window id; with one, makeKeyWindow already
            // decided the key window and Chromium re-picks its own if main is forced afterwards.
            if viaAX { AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue) }
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }

        /// True when the app is frontmost and its focused window is the one we asked for.
        func settled() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            guard let wid else { return true }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            guard let focused = AX.element(appEl, kAXFocusedWindowAttribute), let id = Private.windowID(focused)
            else { return false }
            return id == wid
        }

        queue.async {
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            if let w = item.axWindow, item.isMinimized {
                AXUIElementSetMessagingTimeout(w, 0.15)
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                if let wid { Private.setFrontWindow(pid: pid, windowID: wid) }
            }
            raise()
            if viaAX {
                // Activation from a non-active app may be ignored on macOS 14+, so also ask over AX.
                app.activate()
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            // Setting kAXFrontmost after makeKeyWindow is deliberately skipped when a window id exists:
            // some apps (Chromium, Electron) then re-pick their own key window.

            // Re-assert once if the app finished activating later than the first call and took key elsewhere.
            // Dropped when another focus call has happened since, so a stale one cannot steal focus back.
            DispatchQueue.main.asyncAfter(deadline: .now() + (wasAsleep ? 0.4 : 0.08)) {
                guard generation == focusGeneration else { return }
                queue.async {
                    if !settled() {
                        if let wid { Private.setFrontWindow(pid: pid, windowID: wid) } else { Private.setFrontProcess(pid: pid) }
                        raise()
                    }
                }
            }
        }
    }

    static func close(_ item: WindowItem) {
        guard let w = item.axWindow, let button = AX.element(w, kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    static func minimize(_ item: WindowItem) {
        guard let w = item.axWindow else { return }
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    static func hide(_ item: WindowItem) { NSRunningApplication(processIdentifier: item.pid)?.hide() }
    /// A normal quit, so the app still asks to save. A sleeping app is woken first so it can answer.
    static func quit(_ item: WindowItem) {
        Freezer.shared.wake(item.pid)
        NSRunningApplication(processIdentifier: item.pid)?.terminate()
    }
}

// MARK: - Live previews (ScreenCaptureKit, only with Screen Recording permission)

enum Thumbnails {
    static var cache: [CGWindowID: CGImage] = [:]
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    static func capture(ids: [CGWindowID], maxSize: CGSize, onImage: @escaping (CGWindowID, CGImage) -> Void) {
        guard allowed, !ids.isEmpty else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            else { return }
            let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    guard let window = byID[id], window.frame.width > 1, window.frame.height > 1 else { continue }
                    group.addTask {
                        let filter = SCContentFilter(desktopIndependentWindow: window)
                        let config = SCStreamConfiguration()
                        let scale = min(maxSize.width / window.frame.width, maxSize.height / window.frame.height, 1) * 2
                        config.width = max(2, Int(window.frame.width * scale))
                        config.height = max(2, Int(window.frame.height * scale))
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        guard let image = try? await SCScreenshotManager.captureImage(
                            contentFilter: filter, configuration: config) else { return }
                        await MainActor.run {
                            cache[id] = image
                            onImage(id, image)
                        }
                    }
                }
            }
        }
    }
}
