import AppKit
import Darwin
import IOKit

// MARK: - Values published into the panel

struct AppUsage {
    /// phys_footprint summed over the app's process tree, in bytes.
    var memory: UInt64
    /// Percent of one core (can exceed 100), or nil until a second sample exists.
    var cpu: Double?
}

enum MemoryPressure: String {
    case normal = "NORMAL", warning = "WARN", critical = "CRITICAL"
}

struct SystemUsage {
    var cpu: Double?
    var gpu: Double?
    var pressure: MemoryPressure
    var hot: Bool
}

// MARK: - Sampler

/// Samples system and per-app usage once a second, only while the panel is open, off the main thread.
final class Insights {
    static let shared = Insights()

    /// Called on the main thread with every sample.
    var onSample: ((SystemUsage, [pid_t: AppUsage]) -> Void)?

    private let queue = DispatchQueue(label: "takeoff.insights", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var wanted: [pid_t] = []
    private var generation = 0

    // Touched only on `queue`.
    private var prevTicks: (busy: UInt64, total: UInt64)?
    private var prevProc: [pid_t: UInt64] = [:]
    private var prevTime: UInt64 = 0
    static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    // MARK: activation history (main thread)

    private var lastLeftFront: [pid_t: Date] = [:]
    private var frontPID: pid_t?

    /// Tracks which app was frontmost when, so idle time is real. Call once at launch.
    func trackActivation() {
        frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if let prev = self.frontPID, prev != app.processIdentifier { self.lastLeftFront[prev] = Date() }
            self.frontPID = app.processIdentifier
        }
        // A pid can be reused by a new app; it must not inherit the old one's idle age.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.lastLeftFront.removeValue(forKey: app.processIdentifier)
        }
    }

    /// Seconds since `pid` was last frontmost; 0 for the frontmost app; nil when never observed.
    func idle(_ pid: pid_t) -> TimeInterval? {
        if pid == frontPID { return 0 }
        return lastLeftFront[pid].map { Date().timeIntervalSince($0) }
    }

    // MARK: lifecycle

    func start(pids: [pid_t]) {
        update(pids: pids)
        guard timer == nil else { return }
        lock.lock(); generation += 1; let gen = generation; lock.unlock()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.sample(generation: gen) }
        timer = t
        t.resume()
    }

    func update(pids: [pid_t]) {
        lock.lock(); wanted = pids; lock.unlock()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        lock.lock(); generation += 1; lock.unlock()
        queue.async { [self] in
            prevTicks = nil
            prevProc = [:]
            prevTime = 0
        }
    }

    // MARK: sampling

    private func sample(generation gen: Int) {
        lock.lock(); let pids = wanted; lock.unlock()
        let now = DispatchTime.now().uptimeNanoseconds

        let system = SystemUsage(
            cpu: systemCPU(), gpu: Self.gpuUtilization(), pressure: Self.pressure(),
            hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)

        let children = Self.childMap()

        var snapshot: [pid_t: (mem: UInt64, cpu: UInt64)] = [:]
        var apps: [pid_t: AppUsage] = [:]
        let elapsed = prevTime == 0 ? 0 : Double(now &- prevTime)
        for root in Set(pids) {
            let tree = Self.tree(of: root, children: children)
            var mem: UInt64 = 0, deltaNs = 0.0
            for p in tree {
                if snapshot[p] == nil, let u = Self.usage(p) { snapshot[p] = u }
                guard let u = snapshot[p] else { continue }
                mem += u.mem
                if let before = prevProc[p], u.cpu >= before {
                    deltaNs += Double(u.cpu - before) * Double(Self.timebase.numer) / Double(Self.timebase.denom)
                }
            }
            let hadBefore = prevProc[root] != nil && elapsed > 0
            apps[root] = AppUsage(memory: mem, cpu: hadBefore ? deltaNs / elapsed * 100 : nil)
        }
        prevProc = snapshot.mapValues(\.cpu)
        prevTime = now

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let live = gen == self.generation; self.lock.unlock()
            if live { self.onSample?(system, apps) }
        }
    }

    /// Footprint and cumulative CPU time (mach ticks) of one process.
    static func usage(_ pid: pid_t) -> (mem: UInt64, cpu: UInt64)? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard rc == 0 else { return nil }
        return (info.ri_phys_footprint, info.ri_user_time &+ info.ri_system_time)
    }

    private func systemCPU() -> Double? {
        var cpuCount: natural_t = 0
        var raw: processor_info_array_t?
        var rawCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &raw, &rawCount) == KERN_SUCCESS,
              let raw else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: raw)),
                          vm_size_t(rawCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        for c in 0..<Int(cpuCount) {
            let base = c * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: raw[base + Int(CPU_STATE_USER)]))
            let sys = UInt64(UInt32(bitPattern: raw[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: raw[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: raw[base + Int(CPU_STATE_IDLE)]))
            busy += user + sys + nice
            total += user + sys + nice + idle
        }
        defer { prevTicks = (busy, total) }
        guard let p = prevTicks, total > p.total, busy >= p.busy else { return nil }
        return Double(busy - p.busy) / Double(total - p.total) * 100
    }

    // MARK: system readings

    /// Process tree as parent pid -> child pids, read from every process's parent.
    static func childMap() -> [pid_t: [pid_t]] {
        var children: [pid_t: [pid_t]] = [:]
        for pid in allPIDs() {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
                children[pid_t(info.pbi_ppid), default: []].append(pid)
            }
        }
        return children
    }

    /// `root` followed by all of its descendants.
    static func tree(of root: pid_t, children: [pid_t: [pid_t]]) -> [pid_t] {
        var tree: [pid_t] = [], stack = [root]
        while let p = stack.popLast() {
            tree.append(p)
            stack.append(contentsOf: children[p] ?? [])
        }
        return tree
    }

    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var buffer = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = proc_listallpids(&buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Array(buffer.prefix(Int(got))).filter { $0 > 0 } : []
    }

    /// Highest "Device Utilization %" across GPUs, or nil when the driver does not publish it.
    static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
                == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                                                           kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue {
                best = max(best ?? 0, value)
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return best
    }

    /// The kernel's own pressure level (1 normal, 2 warning, 4 critical), read fresh at every sample.
    static func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return level >= 4 ? .critical : (level >= 2 ? .warning : .normal)
    }
}
