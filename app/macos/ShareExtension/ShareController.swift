import AppKit
import UniformTypeIdentifiers

final class ShareController: ExtensionController {
    override func run(_ context: NSExtensionContext) async throws {
        let items = context.attachments
        guard (1...999).contains(items.count) else { throw CocoaError(.fileReadUnknown) }
        var urls: [URL] = []
        for item in items {
            let url: URL
            if item.hasItemConforming(to: .fileURL) {
                let value = try await item.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil)
                if let file = value as? URL {
                    url = file
                } else if let data = value as? Data, let file = URL(dataRepresentation: data, relativeTo: nil) {
                    url = file
                } else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } else {
                url = try await item.loadItem(ofClass: NSURL.self) as URL
            }
            guard url.isFileURL, url.path.hasPrefix("/") else { throw CocoaError(.fileReadUnsupportedScheme) }
            urls.append(url)
        }
        // Launch Services may split mixed file types. Hand over all bookmarks in one document.
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp")
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey]
        let previous = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        for item in previous where item.pathExtension == "localrelayjob" {
            if let info = try? item.resourceValues(forKeys: keys), info.isRegularFile == true,
               let created = info.creationDate, created.timeIntervalSinceNow < -120 {
                try? FileManager.default.removeItem(at: item)
            }
        }
        let ticket = folder.appendingPathComponent(UUID().uuidString + ".localrelayjob")
        let bookmarks = try urls.map { url -> Data in
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        let payload = try PropertyListEncoder().encode(bookmarks)
        guard payload.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try payload.write(to: ticket, options: .withoutOverwriting)
        let app = getParentAppURL()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL == app }) {
            do {
                _ = try await NSWorkspace.shared.open([ticket], withApplicationAt: app, configuration: config)
                context.completeRequest(returningItems: [], completionHandler: nil)
            } catch {
                try? FileManager.default.removeItem(at: ticket)
                throw error
            }
            return
        }

        // A cold launch can re-register the extension and invalidate an open ShareKit session.
        config.hides = true
        context.completeRequest(returningItems: []) { expired in
            guard !expired else { return }
            let submitted = DispatchSemaphore(value: 0)
            NSWorkspace.shared.open([ticket], withApplicationAt: app, configuration: config) { _, error in
                if let error = error {
                    NSLog("LocalRelay share launch failed (%ld)", (error as NSError).code)
                    try? FileManager.default.removeItem(at: ticket)
                }
                submitted.signal()
            }
            // Keep the extension's background task alive until Launch Services has accepted the job.
            _ = submitted.wait(timeout: .now() + 5)
        }
    }
}
