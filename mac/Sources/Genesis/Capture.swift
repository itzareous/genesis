import AppKit
import ScreenCaptureKit

/// Genesis's eyes: a screenshot of the main display, without Genesis's own windows in it,
/// scaled down to a size the model reads well. Coordinates the model gives back are in this image's pixels.
@MainActor
enum Capture {
    struct Shot {
        let url: URL
        let width: Int // image pixels
        let height: Int
        let screen: CGRect // the display it shows, in global CoreGraphics points (top-left origin)
    }

    static let maxWidth = 1280

    static func mainDisplay(to url: URL) async throws -> Shot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw EarError("No display to look at")
        }
        // Leave Genesis's floating sphere, caption and pointer out of what it sees (it steps aside before clicking
        // under them). The dashboard is an ordinary window, so it stays in: clicks there really land on it.
        let pid = ProcessInfo.processInfo.processIdentifier
        let mine = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer > 0 }
        let filter = SCContentFilter(display: display, excludingWindows: mine)
        let config = SCStreamConfiguration()
        let scale = min(1, Double(maxWidth) / display.frame.width)
        config.width = Int(display.frame.width * scale)
        config.height = Int(display.frame.height * scale)
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
            throw EarError("Couldn't encode the screenshot")
        }
        try jpeg.write(to: url)
        return Shot(url: url, width: image.width, height: image.height, screen: display.frame)
    }
}
