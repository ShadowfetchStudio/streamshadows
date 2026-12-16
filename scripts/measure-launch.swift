// Launch a StreamShadows QA copy with an isolated home and measure it.
//
//   swiftc -O scripts/measure-launch.swift -o /tmp/measure-launch
//   /tmp/measure-launch "<QA app>/Contents/MacOS/StreamShadows" <empty home folder> [seconds]
//
// Use a copy made by scripts/make-qa-app.sh, never the owner's app. Its own bundle
// identifier is what isolates preferences and Keychain items: cfprefsd ignores HOME and
// CFFIXED_USER_HOME, so the copy's domain (for example com.shadowfetch.streamshadows.qa)
// lands in ~/Library/Preferences. Remove it afterwards with `defaults delete <identifier>`.
// The home folder only isolates files the app writes through HOME. The studio starts
// on a muted slate with global shortcuts and automatic updates off, so it needs no
// capture permission and makes no network request. Prints one JSON line:
// time to the first on-screen window taller than 300 pt (polled every 2 ms), then CPU,
// footprint, resident size and wakeups at 5 s and at the end. Ends the app with SIGTERM.
import CoreGraphics
import Darwin
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: measure-launch <executable> <isolated home> [seconds]\n".utf8))
    exit(2)
}
let executable = arguments[1], home = arguments[2]
let seconds = arguments.count > 3 ? Double(arguments[3]) ?? 30 : 30
try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)

var environment = ProcessInfo.processInfo.environment
environment["HOME"] = home
environment["CFFIXED_USER_HOME"] = home
environment["TMPDIR"] = home + "/tmp/"
try FileManager.default.createDirectory(atPath: home + "/tmp", withIntermediateDirectories: true)

let app = Process()
app.executableURL = URL(fileURLWithPath: executable)
app.arguments = ["-sourceMode", "slate", "-shortcutsEnabled", "NO", "-automaticUpdates", "NO",
                 "-ApplePersistenceIgnoreState", "YES"]
app.environment = environment
let ticks: Double = {
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    return Double(base.numer) / Double(base.denom)
}()

struct Sample: Encodable {
    var at_s: Double
    var cpu_ms: Double
    var footprint_mib: Double
    var resident_mib: Double
    var wakeups: UInt64
}

func sample(_ pid: pid_t, at: Double) -> Sample? {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0 }
    }
    guard ok else { return nil }
    return Sample(at_s: at, cpu_ms: Double(info.ri_user_time + info.ri_system_time) * ticks / 1e6,
                  footprint_mib: Double(info.ri_phys_footprint) / 1_048_576,
                  resident_mib: Double(info.ri_resident_size) / 1_048_576,
                  wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
}

let start = DispatchTime.now().uptimeNanoseconds
func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
try app.run()
let pid = app.processIdentifier

var firstWindow: Double?
while firstWindow == nil, elapsed() < 20, app.isRunning {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
        if let bounds = window[kCGWindowBounds as String] as? [String: Any],
           let height = bounds["Height"] as? Double, height > 300 {
            firstWindow = elapsed()
        }
    }
    usleep(2000)
}

var samples: [Sample] = []
for mark in [5.0, seconds] {
    while elapsed() < mark, app.isRunning { usleep(50_000) }
    if let reading = sample(pid, at: elapsed()) { samples.append(reading) }
}
let survived = app.isRunning
app.terminate()
let deadline = Date().addingTimeInterval(5)
while app.isRunning, Date() < deadline { usleep(50_000) }
if app.isRunning { kill(pid, SIGKILL) }

struct Report: Encodable {
    var first_window_ms: Double?
    var ran_until_end: Bool
    var samples: [Sample]
}
let report = Report(first_window_ms: firstWindow.map { ($0 * 1000).rounded() }, ran_until_end: survived, samples: samples)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
print(String(decoding: try encoder.encode(report), as: UTF8.self))
