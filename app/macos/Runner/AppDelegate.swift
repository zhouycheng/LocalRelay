import Cocoa
import UserNotifications
import FlutterMacOS
import Defaults
import DockProgress
import LaunchAtLogin

enum DockIcon: CaseIterable {
    case regular
    case error
    case success
}

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
    private var pendingCommands = [[String]]()
    private var ready = false
    private var launched = false
    private var launchResult: FlutterResult?
    private var shareLaunch = false
    private var failedHandoff = false
    private var consumed = Set<UUID>()

    private var launchArguments: [String] {
        shareLaunch ? ["--hidden"] : Array(CommandLine.arguments.dropFirst())
    }
    private var statusItem: NSStatusItem?
    private var channel: FlutterMethodChannel?
    private var pendingFilesObservation: Defaults.Observation?
    private var pendingStringsObservation: Defaults.Observation?
    private var isLaunchedAsLoginItem: Bool?
    private var pendingLoginItemResults: [FlutterResult] = []
    
    override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // LocalSend handles the close event manually
        return false
    }
    
    func registerMethodChannel(binaryMessenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "main-delegate-channel", binaryMessenger: binaryMessenger)
        channel?.setMethodCallHandler(handleFlutterCall)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if #available(macOS 11, *) {
            completionHandler([.banner, .list])
        } else {
            completionHandler([.alert])
        }
    }

    override func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        launchResult?(launchArguments)
        launchResult = nil
        NSApplication.shared.servicesProvider = self
        UNUserNotificationCenter.current().delegate = self
        if !launchArguments.contains("--hidden") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        
        let localsendBrandColor = NSColor(red: 0, green: 0.392, blue: 0.353, alpha: 0.8) // #00645a
        DockProgress.style = .squircle(color: localsendBrandColor)
        
        isLaunchedAsLoginItem = LaunchAtLogin.wasLaunchedAtLogin
        for result in pendingLoginItemResults {
            result(isLaunchedAsLoginItem)
        }
        pendingLoginItemResults.removeAll()
        
        restoreDestinationFolderAccess()
    }
    
    override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLocalSendFromMenuBar()
        return false
    }
    
    private func setupPendingItemsObservation() {
        self.pendingFilesObservation = Defaults.observe(.pendingFiles) { change in
            guard !Defaults[.pendingFiles].isEmpty else { return }
            self.sendPendingItemsToFlutter()
        }
        
        self.pendingStringsObservation = Defaults.observe(.pendingStrings) { change in
            guard !Defaults[.pendingStrings].isEmpty else { return }
            self.sendPendingItemsToFlutter()
        }
    }
    
    private func setDockIcon(icon: DockIcon) {
        switch icon {
        case .regular:
            NSApplication.shared.applicationIconImage = NSImage(named: NSImage.applicationIconName)
        case .error:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithErrorMark")!
        case .success:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithSuccessMark")!
        }
    }
    
    private func updateStatusBarProgress(_ percent: Int?) {
        guard let button = statusItem?.button else { return }
        guard let percent else {
            let image = NSImage(named: "StatusBarItemIcon")
            image?.size = NSSize(width: 18, height: 18)
            image?.isTemplate = true
            button.image = image
            return
        }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let track = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            track.lineWidth = 2.5
            NSColor.black.withAlphaComponent(0.28).setStroke()
            track.stroke()

            let arc = NSBezierPath()
            arc.lineWidth = track.lineWidth
            arc.lineCapStyle = .round
            arc.appendArc(withCenter: NSPoint(x: rect.midX, y: rect.midY), radius: 7,
                          startAngle: 90, endAngle: 90 - CGFloat(max(1, percent)) * 3.6, clockwise: true)
            NSColor.black.setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = true
        button.image = image
    }

    private func setupStatusBarItem(i18n: [String: String]) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            let image = NSImage(named: "StatusBarItemIcon")
            image!.size = NSSize(width: 18, height: 18)
            image!.isTemplate = true
            button.image = image
            
            let menu = NSMenu()
            
            let openString = i18n["open"]!
            let openItem = NSMenuItem(title: openString, action: #selector(showLocalSendFromMenuBar), keyEquivalent: "o")
            menu.addItem(openItem)
            
            let quitString = i18n["quit"]!
            let quitItem = NSMenuItem(title: quitString, action: #selector(quitApp), keyEquivalent: "q")
            menu.addItem(quitItem)
            
            statusItem?.menu = menu
            
            let dragView = ContentDropView(frame: button.bounds)
            button.addSubview(dragView)
            
            dragView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dragView.topAnchor.constraint(equalTo: button.topAnchor),
                dragView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                dragView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                dragView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
        }
    }
    
    @objc func showLocalSendFromMenuBar() {
        channel?.invokeMethod("showLocalSendFromMenuBar", arguments: nil)
    }
    
    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
    
    func sendPendingItemsToFlutter() {
        let pendingFileBookmarks = Defaults[.pendingFiles]
        let pendingStrings = Defaults[.pendingStrings]
        var filePaths: [String] = []
        
        for bookmark in pendingFileBookmarks {
            if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: bookmark) {
                filePaths.append(url.path)
            }
        }
        
        if filePaths.count != pendingFileBookmarks.count {
            for path in filePaths {
                SecurityScopedResourceManager.shared.stopAccessing(url: URL(fileURLWithPath: path))
            }
            channel?.invokeMethod("shareFailed", arguments: nil)
        } else if !filePaths.isEmpty {
            channel?.invokeMethod("onPendingFiles", arguments: filePaths)
        }
        if !pendingStrings.isEmpty {
            channel?.invokeMethod("onPendingStrings", arguments: pendingStrings)
        }
        
        Defaults[.pendingFiles] = []
        Defaults[.pendingStrings] = []
        
        self.showLocalSendFromMenuBar()
    }
    
    // START: handle opened files
    @MainActor private func handleFlutterCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "methodChannelInitialized":
            /// Any call to the channel is dropped until methodChannelInitialized is called from Flutter
            ready = true
            for command in pendingCommands {
                channel?.invokeMethod("onPendingFiles", arguments: command)
            }
            pendingCommands.removeAll()
            if failedHandoff { channel?.invokeMethod("shareFailed", arguments: nil) }
            setupPendingItemsObservation()
            result(nil)
        case "releaseFiles":
            for path in call.arguments as? [String] ?? [] where path.hasPrefix("/") {
                release(path)
            }
            result(nil)
        case "launchArguments":
            if launched { result(launchArguments) } else { launchResult = result }
        case "availableBytes":
            guard let path = call.arguments as? String,
                  let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path) else {
                result(nil)
                return
            }
            result(attributes[.systemFreeSize])
        case "relayResult":
            let content = UNMutableNotificationContent()
            content.title = "LocalRelay"
            content.body = call.arguments as? String ?? ""
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "delivery", content: content, trigger: nil))
            result(nil)
        case "setupStatusBar":
            let i18n = call.arguments as! [String: String]
            setupStatusBarItem(i18n: i18n)
            result(nil)
        case "restoreWindowFrame":
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            result(window.setFrameUsingName("LocalSendMainWindow"))
        case "configureWindowFrameAutosave":
            let windowFrameStorageName = "LocalSendMainWindow"
            guard let arguments = call.arguments as? [String: Any],
                  let enabled = arguments["enabled"] as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected window frame autosave options", details: nil))
                return
            }
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            if enabled {
                // AppKit reloads the saved frame when enabling autosave. Keep the current placement.
                window.saveFrame(usingName: windowFrameStorageName)
                guard window.setFrameAutosaveName(windowFrameStorageName) else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Window frame autosave name is unavailable", details: nil))
                    return
                }
            } else {
                guard window.setFrameAutosaveName("") else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Could not disable window frame autosave", details: nil))
                    return
                }
                NSWindow.removeFrame(usingName: windowFrameStorageName)
            }
            result(nil)
        case "removeDestinationFolderAccess":
            removeExistingDestinationAccess()
            result(nil)
        case "persistDestinationFolderAccess":
            let folderPath = call.arguments as! String
            do {
                try saveDestinationFolderAccess(folderPath)
                result(nil)
            } catch {
                result(FlutterError(code: "REQUEST_FOLDER_ACCESS_FAILED", message: "An error occurred while requesting folder access", details: nil))
            }
        case "updateStatusBarProgress":
            updateStatusBarProgress(call.arguments as? Int)
            result(nil)
        case "updateDockProgress":
            let progress = call.arguments as! Double
            DockProgress.progress = progress
            result(nil)
        case "setDockIcon":
            let newIconIndex = call.arguments as! Int
            let newIcon = DockIcon.allCases[newIconIndex]
            setDockIcon(icon: newIcon)
            result(nil)
        case "getLaunchAtLogin":
            result(LaunchAtLogin.isEnabled)
        case "setLaunchAtLogin":
            if let launchAtLogin = call.arguments as? Bool {
                LaunchAtLogin.isEnabled = launchAtLogin
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "getLaunchAtLoginMinimized":
            result(UserDefaults.standard.bool(forKey: "launchAtLoginMinimized"))
        case "setLaunchAtLoginMinimized":
            if let launchAtLoginMinimized = call.arguments as? Bool {
                UserDefaults.standard.set(launchAtLoginMinimized, forKey: "launchAtLoginMinimized")
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "isLaunchedAsLoginItem":
            if let isLaunchedAsLoginItem = isLaunchedAsLoginItem {
                result(isLaunchedAsLoginItem)
            } else {
                // The launch Apple event is only available in `applicationDidFinishLaunching`.
                pendingLoginItemResults.append(result)
            }
        case "isReduceMotionEnabled":
            result(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        case "openFirewallSettings":
            openFirewallSettings()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    private func saveDestinationFolderAccess(_ folderPath: String) throws {
        let folderURL = URL(fileURLWithPath: folderPath)
        let bookmarkData = try folderURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        Defaults[.destinationFolderBookmark] = bookmarkData
    }
    
    private func removeExistingDestinationAccess() {
        guard let existingBookmarkData = Defaults[.destinationFolderBookmark] else { return }
        if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: existingBookmarkData) {
            SecurityScopedResourceManager.shared.stopAccessing(url: url)
            Defaults[.destinationFolderBookmark] = nil
        }
    }
    
    private func restoreDestinationFolderAccess() {
        guard let bookmarkData = Defaults[.destinationFolderBookmark] else { return }
        do {
            var isStale = false
            let url = try URL(resolvingBookmarkData: bookmarkData, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
            if !isStale {
                let _ = url.startAccessingSecurityScopedResource()
            }
        } catch {
            print("Failed to restore folder access: \(error)")
        }
    }
    
    // AppKit can deliver command-line paths as open events before Dart hands
    // the same batch to the resident process. Keep these out of shared defaults.
    private func opened(_ paths: [String]) {
        if !ready && CommandLine.arguments.dropFirst().first.map({ ["--relay-default", "--relay-group"].contains($0) }) == true {
            return
        }
        guard !paths.isEmpty else { return }
        let urls = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        guard let ticket = urls.first(where: { $0.pathExtension == "localrelayjob" }) else {
            dispatchFiles(paths)
            return
        }
        if !launched { shareLaunch = true }
        func fail() {
            if ready { channel?.invokeMethod("shareFailed", arguments: nil) } else { failedHandoff = true }
        }
        guard let token = UUID(uuidString: ticket.deletingPathExtension().lastPathComponent),
              !consumed.contains(token), urls.count == 1,
              let home = getpwuid(getuid())?.pointee.pw_dir else { return }
        // Only the two extension containers can choose a route. Never take an action from the document.
        let containers = URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Containers")
        let actions = ["SingleShare": "--relay-default", "GroupShare": "--relay-group"]
        let dir = ticket.deletingLastPathComponent().path
        guard let route = actions.first(where: {
            containers.appendingPathComponent("app.localrelay.desktop." + $0.key + "/Data/tmp").path == dir
        })?.value,
              let meta = try? ticket.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink == false, (meta.fileSize ?? Int.max) <= 16 * 1024 * 1024,
              let created = meta.creationDate, abs(created.timeIntervalSinceNow) < 60,
              let payload = try? Data(contentsOf: ticket),
              let bookmarks = try? PropertyListDecoder().decode([Data].self, from: payload),
              (1...999).contains(bookmarks.count) else {
            fail()
            return
        }
        consumed.insert(token)
        DispatchQueue.main.asyncAfter(deadline: .now() + 65) { [weak self] in self?.consumed.remove(token) }
        try? FileManager.default.removeItem(at: ticket)
        var selected = [URL]()
        do {
            for bookmark in bookmarks {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                guard !stale, url.isFileURL else { throw CocoaError(.fileReadUnknown) }
                if url.startAccessingSecurityScopedResource() {
                    scoped[url.path, default: []].append(url)
                }
                selected.append(url)
            }
            dispatchFiles([route] + selected.map { $0.path })
        } catch {
            for url in selected { release(url.path) }
            fail()
        }
    }

    private var scoped = [String: [URL]]()
    private func release(_ path: String) {
        if let url = scoped[path]?.popLast() {
            url.stopAccessingSecurityScopedResource()
            if scoped[path]?.isEmpty == true { scoped[path] = nil }
            return
        }
        SecurityScopedResourceManager.shared.stopAccessing(url: URL(fileURLWithPath: path))
    }

    override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        opened([filename])
        return true
    }

    override func application(_ sender: NSApplication, openFiles filenames: [String]) {
        opened(filenames)
        sender.reply(toOpenOrPrint: .success)
    }

    override func application(_ application: NSApplication, open urls: [URL]) {
        opened(urls.filter { $0.isFileURL }.map { $0.path })
    }

    @objc func sendRelayFiles(_ pasteboard: NSPasteboard, userData: String, error: NSErrorPointer) {
        guard ["--relay-default", "--relay-group"].contains(userData),
              let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return }
        dispatchFiles([userData] + urls.map { $0.path })
    }

    private func dispatchFiles(_ command: [String]) {
        if ready {
            channel?.invokeMethod("onPendingFiles", arguments: command)
        } else {
            pendingCommands.append(command)
        }
    }
}
