import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OhmMemory
@preconcurrency import ScreenCaptureKit
import Vision

// MARK: - Types

/// Lightweight text-only snapshot of the currently active macOS application window.
struct ActivityWindowMetadata: Sendable, Equatable {
    let bundleID: String
    let appName: String
    let pid: pid_t
    let windowID: CGWindowID?
    let windowTitle: String
    let url: String?
}

// MARK: - ActivitySnapshotReader

/// Reads frontmost window metadata using CoreGraphics (no Accessibility prompt required) and optionally extracts
/// visible text with on-device Vision OCR while retaining zero image buffers in RAM.
enum ActivitySnapshotReader {
    // MARK: - Static Variables

    /// Upper bound on captured screenshot dimension for fast, low-memory on-device text recognition.
    private static let maxOCRSide: CGFloat = 1_024
    private static let ocrQueue = DispatchQueue(label: "app.ohm.activity-watcher.ocr", qos: .utility)

    // MARK: - Actions - System Probes

    /// True when macOS secure event input is enabled (for example in a password field or Terminal secure input).
    static func isSecureInputActive() -> Bool {
        IsSecureEventInputEnabled()
    }

    /// True only when Screen Recording permission has already been granted. Never triggers a system prompt.
    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Reads the frontmost application's bundle ID, name, top on-screen window title, and optional document URL.
    @MainActor
    static func readFrontmostMetadata() -> ActivityWindowMetadata? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? ""
        guard !bundleID.isEmpty || !appName.isEmpty else { return nil }

        let (windowID, windowTitle) = frontmostWindowInfo(for: pid)
        let documentURL = focusedDocumentURLIfTrusted(for: pid)

        return ActivityWindowMetadata(
            bundleID: bundleID,
            appName: appName,
            pid: pid,
            windowID: windowID,
            windowTitle: windowTitle,
            url: documentURL
        )
    }

    // MARK: - Actions - Screen Text

    /// Captures a single downscaled frame of `windowID` and runs `.fast` on-device Vision text recognition inside
    /// an `autoreleasepool` so the temporary `CGImage` is freed immediately. Returns `""` if permission is missing
    /// or the window is unavailable. Never prompts for Screen Recording permission.
    static func recognizeWindowText(windowID: CGWindowID, pid: pid_t) async -> String {
        guard hasScreenRecordingPermission() else { return "" }
        guard let image = await captureDownscaledWindowImage(windowID: windowID, pid: pid) else {
            return ""
        }
        return await recognizeText(in: image)
    }

    private static func captureDownscaledWindowImage(windowID: CGWindowID, pid: pid_t) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard
                let window = content.windows.first(where: {
                    $0.windowID == windowID && $0.owningApplication?.processID == pid
                })
            else {
                return nil
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = filter.contentRect.size
            let longestSide = max(size.width, size.height, 1)
            let scale = min(CGFloat(filter.pointPixelScale), maxOCRSide / longestSide)

            let configuration = SCStreamConfiguration()
            configuration.width = max(1, Int(size.width * scale))
            configuration.height = max(1, Int(size.height * scale))
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            return nil
        }
    }

    private static func recognizeText(in image: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            ocrQueue.async {
                let text = autoreleasepool { () -> String in
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .fast
                    request.usesLanguageCorrection = false
                    request.minimumTextHeight = 0.015

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    do {
                        try handler.perform([request])
                    } catch {
                        return ""
                    }
                    guard let observations = request.results, !observations.isEmpty else { return "" }

                    var lines: [String] = []
                    lines.reserveCapacity(min(observations.count, 64))
                    var charBudget = ActivityMemoryStore.maxSummaryLength
                    for observation in observations {
                        guard let candidate = observation.topCandidates(1).first?.string else { continue }
                        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        if trimmed.count >= charBudget {
                            lines.append(String(trimmed.prefix(charBudget)))
                            break
                        }
                        lines.append(trimmed)
                        charBudget -= trimmed.count + 1
                    }
                    return lines.joined(separator: "\n")
                }
                continuation.resume(returning: text)
            }
        }
    }

    // MARK: - Actions - Window Metadata

    private static func frontmostWindowInfo(for pid: pid_t) -> (CGWindowID?, String) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return (nil, "")
        }
        var fallbackID: CGWindowID?
        for entry in list {
            guard
                let ownerPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                ownerPID == pid
            else { continue }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }

            let windowID = (entry[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) }
            if fallbackID == nil { fallbackID = windowID }

            if let title = entry[kCGWindowName as String] as? String {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return (windowID, trimmed)
                }
            }
        }
        return (fallbackID, "")
    }

    /// Reads the focused window's `AXDocument` attribute only when Accessibility is already granted (never prompts).
    private static func focusedDocumentURLIfTrusted(for pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindowRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef)
                == .success,
            let focusedWindowRef
        else { return nil }
        let windowElement = focusedWindowRef as! AXUIElement
        var documentRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(windowElement, kAXDocumentAttribute as CFString, &documentRef) == .success,
            let rawDocument = documentRef as? String
        else { return nil }
        let trimmed = rawDocument.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
