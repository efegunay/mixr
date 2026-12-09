import AppKit
import Darwin

/// The user-facing app that owns an audio process.
struct ResolvedApp: Equatable {
    let pid: pid_t
    let bundleID: String?
    let name: String
    let bundleURL: URL?
}

/// Maps an audio-producing process (often a helper or XPC service) to the app the user sees.
///
/// Browsers and Electron apps play audio from helper processes (for Safari it is a WebKit XPC
/// service outside Safari.app). Order tried:
/// 1. The process itself, if it is a top-level `.app`.
/// 2. Its "responsible" process (private libsystem call, looked up at runtime; skipped if missing).
/// 3. The outermost `.app` in its executable path (helpers nested inside the app bundle).
/// 4. Its parent processes.
enum AppResolver {
    static func resolve(pid: pid_t, coreAudioBundleID: String?) -> ResolvedApp? {
        if let app = topLevelApp(pid: pid) { return app }

        if let responsible = responsiblePID(for: pid), let app = topLevelApp(pid: responsible) {
            return app
        }

        if let path = executablePath(pid: pid), let bundleURL = outermostAppBundle(inPath: path) {
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleURL.map { normalize($0.path) } == normalize(bundleURL.path)
            }) {
                return ResolvedApp(running)
            }
            let bundle = Bundle(url: bundleURL)
            return ResolvedApp(
                pid: pid,
                bundleID: bundle?.bundleIdentifier ?? coreAudioBundleID,
                name: displayName(bundle: bundle, url: bundleURL),
                bundleURL: bundleURL
            )
        }

        var current = pid
        for _ in 0..<8 {
            guard let parent = parentPID(of: current), parent > 1, parent != current else { break }
            if let app = topLevelApp(pid: parent) { return app }
            current = parent
        }
        return nil
    }

    /// Returns the outermost `*.app` bundle in a file path, e.g.
    /// `/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper`
    /// gives `/Applications/Foo.app`.
    static func outermostAppBundle(inPath path: String) -> URL? {
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            components.append(String(component))
            if component.hasSuffix(".app") {
                return URL(fileURLWithPath: "/" + components.joined(separator: "/"), isDirectory: true)
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func topLevelApp(pid: pid_t) -> ResolvedApp? {
        guard let running = NSRunningApplication(processIdentifier: pid),
              let url = running.bundleURL, isTopLevelAppBundle(path: url.path)
        else { return nil }
        return ResolvedApp(running)
    }

    /// True for a `.app` bundle that is not nested inside another `.app`. Compares plain paths:
    /// `URL` equality also compares the trailing slash, which differs between `bundleURL` and
    /// `URL(fileURLWithPath:isDirectory:)` and made every top-level app fail this check.
    static func isTopLevelAppBundle(path: String) -> Bool {
        let normalized = normalize(path)
        guard normalized.hasSuffix(".app"), let outermost = outermostAppBundle(inPath: normalized) else { return false }
        return normalize(outermost.path) == normalized
    }

    private static func normalize(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func displayName(bundle: Bundle?, url: URL) -> String {
        if let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String { return name }
        if let name = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String { return name }
        return url.deletingPathExtension().lastPathComponent
    }

    private static func executablePath(pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is 4 * MAXPATHLEN in libproc.h.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// `responsibility_get_pid_responsible_for_pid` is private and undocumented. It is looked up
    /// at runtime so the app still works (with less accurate grouping) if it disappears.
    private typealias ResponsibilityFunction = @convention(c) (pid_t) -> pid_t
    private static let responsibilityFunction: ResponsibilityFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
    }()

    private static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let function = responsibilityFunction else { return nil }
        let result = function(pid)
        return result > 0 && result != pid ? result : nil
    }
}

private extension ResolvedApp {
    init(_ running: NSRunningApplication) {
        self.init(
            pid: running.processIdentifier,
            bundleID: running.bundleIdentifier,
            name: running.localizedName ?? running.bundleURL?.deletingPathExtension().lastPathComponent ?? "App",
            bundleURL: running.bundleURL
        )
    }
}
