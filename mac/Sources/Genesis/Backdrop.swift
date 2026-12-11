import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Looks at what's on screen behind the widget, as a tiny luminance grid, so each dot can turn
/// black over light content and white over dark content. Needs Screen Recording permission;
/// Genesis's own window is excluded from the capture.
@MainActor
final class Backdrop {
    /// False while first-run setup is open: setup asks for screen recording itself, with an explanation.
    nonisolated(unsafe) static var mayAsk = true
    nonisolated static let grid = 24
    /// Row-major from the top-left, 0 (dark) ... 1 (light). Nil until the first sample arrives.
    private(set) var luma: [Float]?
    var onAvailability: ((Bool) -> Void)?

    private var filter: SCContentFilter?
    private var filterBuilt = Date.distantPast
    private var busy = false
    private var lastSample = Date.distantPast
    private var asked = false
    private var available = false {
        didSet { if available != oldValue { onAvailability?(available) } }
    }

    /// Call every frame; samples a few times a second.
    func tick(view: NSView) {
        guard !busy, Date().timeIntervalSince(lastSample) > 0.3, let window = view.window else { return }
        guard CGPreflightScreenCaptureAccess() else {
            // One system prompt, ever, and not while first-run setup is still to explain it.
            if !asked && Self.mayAsk { asked = true; CGRequestScreenCaptureAccess() }
            available = false
            lastSample = Date().addingTimeInterval(4) // re-check now and then
            return
        }
        busy = true
        lastSample = Date()
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        Task {
            defer { busy = false }
            do {
                let grid = try await capture(cocoaRect: rect, windowID: CGWindowID(window.windowNumber))
                luma = grid
                available = true
            } catch {
                filter = nil // rebuild next time (display or window list may have changed)
            }
        }
    }

    private func capture(cocoaRect: CGRect, windowID: CGWindowID) async throws -> [Float] {
        if filter == nil || Date().timeIntervalSince(filterBuilt) > 10 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mid = CGPoint(x: cocoaRect.midX, y: Self.flip(cocoaRect.midY))
            guard let display = content.displays.first(where: { $0.frame.contains(mid) }) ?? content.displays.first else {
                throw CocoaError(.featureUnsupported)
            }
            let mine = content.windows.filter { $0.windowID == windowID }
            filter = SCContentFilter(display: display, excludingWindows: mine)
            filterBuilt = Date()
            displayFrame = display.frame
        }
        guard let filter else { throw CocoaError(.featureUnsupported) }

        // ScreenCaptureKit wants the rect in the display's own top-left coordinates.
        let topLeft = CGRect(x: cocoaRect.minX, y: Self.flip(cocoaRect.maxY), width: cocoaRect.width, height: cocoaRect.height)
        let config = SCStreamConfiguration()
        config.sourceRect = topLeft.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        config.width = Self.grid
        config.height = Self.grid
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Self.luminance(image)
    }

    private var displayFrame = CGRect.zero

    /// Cocoa's global y (bottom-left origin) to CoreGraphics' (top-left of the main display).
    private static func flip(_ y: CGFloat) -> CGFloat {
        (NSScreen.screens.first?.frame.height ?? 0) - y
    }

    private static func luminance(_ image: CGImage) -> [Float] {
        let n = grid
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        return (0..<n * n).map { i in
            let r = Float(px[i * 4]), g = Float(px[i * 4 + 1]), b = Float(px[i * 4 + 2])
            return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
        }
    }
}
