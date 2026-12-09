import AppKit
import Darwin

/// Pid of the helper, read by `stop` from the termination signal handlers.
private var watchdogPID: pid_t = 0
/// Set by `stop`, so the respawn hook knows the helper exited on purpose.
private var watchdogStopping = false
/// Write end of the heartbeat pipe, and the timer that feeds it. Both live on the main queue.
private var heartbeatFD: Int32 = -1
private var heartbeatTimer: DispatchSourceTimer?

/// A second copy of this executable, started as `TakeOff --watchdog <parent pid>`. It shows no UI.
/// If TakeOff dies without cleaning up (crash, kill -9) it re-enables the system Cmd+Tab and
/// resumes every app listed in the sleeping state file, then exits. If TakeOff hangs instead
/// (no heartbeat for 10 s) it does the same restore but leaves the parent alone.
enum Watchdog {
    private static let beatInterval: TimeInterval = 2
    private static let hangNanos: UInt64 = 10_000_000_000

    /// Monotonic clock that stops while the Mac sleeps, so a sleep is never mistaken for a hang.
    private static func uptimeNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Starts the helper. If it dies while TakeOff runs, it is started again.
    static func launch() {
        guard watchdogPID == 0, let exe = Bundle.main.executableURL else { return }
        signal(SIGPIPE, SIG_IGN)   // a heartbeat write to a dead helper must not kill TakeOff
        watchdogStopping = false
        let helper = Process()
        helper.executableURL = exe
        helper.arguments = ["--watchdog", String(getpid())]
        let beat = Pipe()
        helper.standardInput = beat
        helper.standardOutput = FileHandle.nullDevice
        helper.terminationHandler = { _ in
            DispatchQueue.main.async {
                watchdogPID = 0
                heartbeatTimer?.cancel()
                heartbeatTimer = nil
                if heartbeatFD >= 0 { close(heartbeatFD); heartbeatFD = -1 }
                guard !watchdogStopping else { return }
                FileHandle.standardError.write(Data("takeoff: watchdog exited, restarting it\n".utf8))
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { launch() }
            }
        }
        do {
            try helper.run()
            watchdogPID = helper.processIdentifier
            // Keep only the write end; the helper owns the read end.
            heartbeatFD = dup(beat.fileHandleForWriting.fileDescriptor)
            beat.fileHandleForReading.closeFile()
            beat.fileHandleForWriting.closeFile()
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now(), repeating: beatInterval)
            timer.setEventHandler {
                var byte: UInt8 = 1
                if heartbeatFD >= 0 { _ = write(heartbeatFD, &byte, 1) }
            }
            timer.resume()
            heartbeatTimer = timer
        } catch {
            FileHandle.standardError.write(Data("takeoff: watchdog failed to start: \(error)\n".utf8))
        }
    }

    /// A clean quit has already restored everything, so the helper is stopped instead of repeating it.
    static func stop() {
        watchdogStopping = true
        if watchdogPID > 0 { kill(watchdogPID, SIGTERM) }
    }

    /// Entry point of the helper process. Never returns.
    static func run(parent: pid_t) -> Never {
        guard parent > 1, kill(parent, 0) == 0 else { exit(0) }   // parent already gone: nothing to guard
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        source.setEventHandler { restore(parent, reason: "exited") }
        source.resume()

        // Heartbeat: the parent writes a byte to our stdin every few seconds.
        var lastBeat = uptimeNanos()
        var restoredForHang = false
        let reader = DispatchSource.makeReadSource(fileDescriptor: 0, queue: .main)
        reader.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 64)
            let n = read(0, &buffer, buffer.count)
            if n > 0 {
                lastBeat = uptimeNanos()
                restoredForHang = false
            } else {
                reader.cancel()   // EOF: the parent is gone, and the exit source above does the restore
            }
        }
        reader.resume()
        let check = DispatchSource.makeTimerSource(queue: .main)
        check.schedule(deadline: .now() + 2, repeating: 2)
        check.setEventHandler {
            guard !restoredForHang, uptimeNanos() - lastBeat > hangNanos else { return }
            restoredForHang = true   // restore once per hang; the parent is left running
            restoreSwitcherAndApps(note: "parent \(parent) silent for 10 s")
        }
        check.resume()

        // The parent may have died between the check above and the source being armed.
        if kill(parent, 0) != 0 { restore(parent, reason: "exited") }
        dispatchMain()
    }

    private static func restoreSwitcherAndApps(note: String) {
        Private.setNativeSwitcher(enabled: true)
        let pids = SleepState.read()
        for pid in pids { kill(pid, SIGCONT) }
        SleepState.write([])
        FileHandle.standardError.write(Data(
            "takeoff-watchdog: \(note), system switcher restored, \(pids.count) pids resumed\n".utf8))
    }

    private static func restore(_ parent: pid_t, reason: String) -> Never {
        restoreSwitcherAndApps(note: "parent \(parent) \(reason)")
        exit(0)
    }
}
