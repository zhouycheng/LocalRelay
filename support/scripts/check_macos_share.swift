// Run after enabling both extensions. Enumerates services without sending files.
import AppKit

let app = NSApplication.shared
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }
let files = ["sample.jpg", "sample.pdf", "folder", "Sample.app"].map { root.appendingPathComponent($0) }
for file in files.prefix(2) { try Data().write(to: file) }
for dir in files.suffix(2) { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
for group in files.map({ [$0] }) + [files] {
    let names = NSSharingService.sharingServices(forItems: group).map { $0.title }
    let relay = names.filter { $0.hasPrefix("LocalRelay") }
    print(group.map { $0.lastPathComponent }, relay)
    guard relay.sorted() == ["LocalRelay 单发", "LocalRelay 群发"].sorted() else { exit(1) }
}
