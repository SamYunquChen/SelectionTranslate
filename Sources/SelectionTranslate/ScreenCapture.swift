import AppKit
import CoreGraphics

@MainActor
enum ScreenCapture {
    static func selectRegion() async throws -> Data? {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw Failure.permissionRequired
        }

        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("SelectionTranslate-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }

        let output = folder.appendingPathComponent("capture.png")
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-s", "-x", "-t", "png", output.path]
        process.standardError = errors
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard files.fileExists(atPath: output.path) else {
            let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Escape, no selected region, or the system's Control-to-clipboard override.
            if status == 0 || diagnostic.isEmpty { return nil }
            throw Failure.captureFailed
        }
        guard status == 0 else { throw Failure.captureFailed }
        let png = try Data(contentsOf: output)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else { throw Failure.clipboardFailed }
        return png
    }

    enum Failure: LocalizedError {
        case permissionRequired, captureFailed, clipboardFailed

        var errorDescription: String? {
            switch self {
            case .permissionRequired: "截图翻译需要屏幕录制权限。"
            case .captureFailed: "无法完成截图，请重新框选。"
            case .clipboardFailed: "无法将截图写入剪贴板，请重试。"
            }
        }
    }
}
