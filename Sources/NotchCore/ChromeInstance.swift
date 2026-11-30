import Darwin
import Foundation

/// A browser's main process owns both its native-messaging hosts and its audio helpers.
public struct ChromeInstance: Hashable {
    public let bundle: String
    public let pid: pid_t

    public init?(bundleID: String?, pid: pid_t?) {
        guard let bundle = bundleID?.lowercased(), Self.supports(bundle), let pid, pid > 0 else { return nil }
        self.bundle = bundle
        self.pid = pid
    }

    public static func supports(_ bundleID: String) -> Bool {
        let bundle = bundleID.lowercased()
        return bundle == "com.google.chrome" || bundle == "com.google.chrome.for.testing"
    }

    public static func owning(_ sourcePID: pid_t) -> Self? {
        var current = sourcePID
        for _ in 0..<12 where current > 1 {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            if proc_pidpath(current, &buffer, UInt32(buffer.count)) > 0 {
                let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
                let url = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                if url.pathExtension == "app", let app = Bundle(url: url),
                   app.executableURL?.resolvingSymlinksInPath().path == executable.path,
                   let browser = Self(bundleID: app.bundleIdentifier, pid: current) { return browser }
            }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_ppid != UInt32(current) else { break }
            current = pid_t(info.pbi_ppid)
        }
        return nil
    }
}
