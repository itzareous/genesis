// Screenshot just the Genesis dashboard window: swift scripts/dashboard-shot.swift out.png
import CoreGraphics
import Foundation

let out = CommandLine.arguments.dropFirst().first ?? "dashboard.png"
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let dashboard = windows
    .filter { ($0[kCGWindowOwnerName as String] as? String) == "Genesis" && ($0[kCGWindowLayer as String] as? Int) == 0 }
    .max { a, b in
        let w = { (d: [String: Any]) -> Double in let r = d[kCGWindowBounds as String] as? [String: Double] ?? [:]; return (r["Width"] ?? 0) * (r["Height"] ?? 0) }
        return w(a) < w(b)
    }
guard let id = dashboard?[kCGWindowNumber as String] as? Int else {
    FileHandle.standardError.write("No Genesis dashboard window on screen.\n".data(using: .utf8)!)
    exit(1)
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
p.arguments = ["-x", "-o", "-l", String(id), out]
try p.run()
p.waitUntilExit()
print(out)
