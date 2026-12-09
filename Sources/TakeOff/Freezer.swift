import AppKit
import Darwin

/// Every pid currently stopped, kept on disk for the watchdog to resume after a crash or hang.
enum SleepState {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TakeOff/sleeping.json")
    }

    static func read() -> [pid_t] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([pid_t].self, from: data)) ?? []
    }

    static func write(_ pids: [pid_t]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(pids).write(to: url, options: .atomic)
    }
}

// MARK: - Sleep and wake

/// Sleep is SIGSTOP on the app and every process below it; wake is SIGCONT on the same set.
/// The app keeps its memory and resumes exactly where it stopped.
final class Freezer {
    static let shared = Freezer()

    private let lock = NSLock()
    /// App pid -> every pid stopped with it (the app first, then its descendants).
    private var frozen: [pid_t: [pid_t]] = [:]

    private init() {}

    var sleeping: Set<pid_t> {
        lock.lock(); defer { lock.unlock() }
        return Set(frozen.keys)
    }

    func isSleeping(_ pid: pid_t) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return frozen[pid] != nil
    }

    /// Call once at launch: resumes anything a crashed run left stopped, then watches app lifecycle.
    func start() {
        for pid in SleepState.read() { kill(pid, SIGCONT) }
        SleepState.write([])
        let center = NSWorkspace.shared.notificationCenter
        // An app that comes to the front by any route (Dock, click) must not be frozen.
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.wake(app.processIdentifier)
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.lock.lock(); self.frozen.removeValue(forKey: app.processIdentifier); self.lock.unlock()
            self.persist()
        }
    }

    private static let neverFreeze: Set<String> = [
        "Finder", "Dock", "WindowServer", "loginwindow", "SystemUIServer", "ControlCenter", "TakeOff",
    ]

    /// Never the frontmost app, TakeOff, the system's own processes, or any com.apple.* app.
    static func canSleep(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, !app.isTerminated, pid > 1, pid != getpid(),
              pid != NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        if let id = app.bundleIdentifier, id.hasPrefix("com.apple.") { return false }
        if let name = app.localizedName, neverFreeze.contains(name) { return false }
        if let exe = app.executableURL?.lastPathComponent, neverFreeze.contains(exe) { return false }
        return true
    }

    /// Sleeps the app if the rules allow it. Returns whether it is now asleep.
    @discardableResult
    func sleep(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), Self.canSleep(app) else { return false }
        return isSleeping(pid) || freeze(pid)
    }

    /// Stops the process tree rooted at `pid`. Callers apply `canSleep` first.
    /// Refuses when TakeOff sits below `pid`. Never stops a descendant that is itself a regular app
    /// (it is a separate app the user can activate, and it is left running).
    @discardableResult
    func freeze(_ pid: pid_t) -> Bool {
        let children = Insights.childMap()
        let me = getpid()
        guard !Insights.tree(of: pid, children: children).contains(me) else { return false }
        var tree: [pid_t] = [], stack = [pid]
        while let p = stack.popLast() {
            tree.append(p)
            for c in children[p] ?? [] where !Self.isRegularApp(c) {
                stack.append(c)
            }
        }
        // Record and persist before stopping, so a kill landing mid-freeze still finds the pids.
        lock.lock(); frozen[pid] = tree; lock.unlock()
        persist()
        guard kill(pid, SIGSTOP) == 0 else {
            lock.lock(); frozen.removeValue(forKey: pid); lock.unlock()
            persist()
            return false
        }
        for p in tree.dropFirst() { kill(p, SIGSTOP) }
        return true
    }

    /// Drops every sleeping app that is gone or no longer stopped (the watchdog resumed it after a
    /// hang, or something else did), so the panel and the window listing stop treating it as asleep.
    func reconcile() {
        lock.lock()
        var dropped: [[pid_t]] = []
        for (pid, tree) in frozen {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
            if n != size || info.pbi_status != UInt32(SSTOP) {
                frozen.removeValue(forKey: pid)
                dropped.append(tree)
            }
        }
        lock.unlock()
        guard !dropped.isEmpty else { return }
        for tree in dropped { for p in tree.dropFirst() { kill(p, SIGCONT) } }
        persist()
    }

    private static func isRegularApp(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    /// Resumes the app and everything stopped with it. Returns whether it was asleep.
    @discardableResult
    func wake(_ pid: pid_t) -> Bool {
        lock.lock(); let tree = frozen.removeValue(forKey: pid); lock.unlock()
        guard let tree else { return false }
        for p in tree.reversed() { kill(p, SIGCONT) }
        persist()
        return true
    }

    func wakeAll() {
        for pid in sleeping { wake(pid) }
    }

    private func persist() {
        lock.lock(); let all = frozen.values.flatMap { $0 }; lock.unlock()
        SleepState.write(all)
    }
}
