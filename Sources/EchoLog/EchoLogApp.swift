import SwiftUI
import AppKit

@main
struct EchoLogMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let coordinator = RecordingCoordinator.shared
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var libraryWindow: NSWindow?
    private var floatingCaptionPanel: NSPanel?
    private let navigationState = WindowNavigationState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as a lightweight menu bar app by default (no Dock icon until Library window opens)
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupMenuBar()
        coordinator.onStateChanged = { [weak self] state in
            self?.updateStatusIcon(for: state)
        }
        coordinator.bootstrap()
        updateStatusIcon(for: coordinator.state)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 EchoLog", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 EchoLog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu (enables Cmd+C/V/X/A/Z in search & note fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu (enables Cmd+W)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openLibraryWindow(destination: .allRecordings)
        }
        return true
    }

    // MARK: - Menu Bar Setup

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "EchoLog · 24小时全自动录音"
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                coordinator: coordinator,
                settings: coordinator.settings,
                retention: coordinator.retentionManager,
                player: coordinator.playerController,
                transcriber: coordinator.transcriber,
                onOpenLibrary: { [weak self] in
                    self?.closePopover()
                    self?.openLibraryWindow(destination: .allRecordings)
                },
                onOpenLiveTranscript: { [weak self] in
                    self?.closePopover()
                    self?.openLibraryWindow(destination: .liveTranscript)
                },
                onOpenTimeRangeExtract: { [weak self] in
                    self?.closePopover()
                    self?.openLibraryWindow(destination: .timeRangeExtract)
                },
                onToggleFloatingCaption: { [weak self] in
                    self?.closePopover()
                    self?.toggleFloatingCaptionPanel()
                },
                onOpenSettings: { [weak self] in
                    self?.closePopover()
                    self?.openLibraryWindow(destination: .settings)
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
        self.popover = popover
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            coordinator.refreshLibrary()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func showContextMenu() {
        closePopover()
        let menu = NSMenu()

        let statusTitleItem = NSMenuItem(title: coordinator.state.statusTitle, action: nil, keyEquivalent: "")
        statusTitleItem.isEnabled = false
        menu.addItem(statusTitleItem)
        menu.addItem(.separator())

        let pauseTitle = coordinator.isManuallyPaused ? "恢复自动录音" : "临时暂停录音"
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(menuTogglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        if coordinator.state.isRecording {
            let splitItem = NSMenuItem(title: "立即切分新一段", action: #selector(menuSplitNow), keyEquivalent: "")
            splitItem.target = self
            menu.addItem(splitItem)
        }

        menu.addItem(.separator())

        let liveItem = NSMenuItem(title: "打开实时转录…", action: #selector(menuOpenLiveTranscript), keyEquivalent: "t")
        liveItem.target = self
        menu.addItem(liveItem)

        let extractItem = NSMenuItem(title: "时间段回溯摘取…", action: #selector(menuOpenTimeRangeExtract), keyEquivalent: "e")
        extractItem.target = self
        menu.addItem(extractItem)

        let captionItem = NSMenuItem(title: "显示 / 隐藏悬浮实时字幕", action: #selector(menuToggleFloatingCaption), keyEquivalent: "")
        captionItem.target = self
        menu.addItem(captionItem)

        let libraryItem = NSMenuItem(title: "打开历史录音库…", action: #selector(menuOpenLibrary), keyEquivalent: "l")
        libraryItem.target = self
        menu.addItem(libraryItem)

        let folderItem = NSMenuItem(title: "在 Finder 中打开录音文件夹", action: #selector(menuOpenFolder), keyEquivalent: "")
        folderItem.target = self
        menu.addItem(folderItem)

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 EchoLog", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTogglePause() {
        coordinator.toggleManualPause()
    }

    @objc private func menuSplitNow() {
        coordinator.splitSegmentNow()
    }

    @objc private func menuOpenLibrary() {
        openLibraryWindow(destination: .allRecordings)
    }

    @objc private func menuOpenLiveTranscript() {
        openLibraryWindow(destination: .liveTranscript)
    }

    @objc private func menuOpenTimeRangeExtract() {
        openLibraryWindow(destination: .timeRangeExtract)
    }

    @objc private func menuToggleFloatingCaption() {
        toggleFloatingCaptionPanel()
    }

    @objc private func menuOpenFolder() {
        coordinator.retentionManager.openStorageFolder()
    }

    @objc private func menuOpenSettings() {
        openLibraryWindow(destination: .settings)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Dynamic Menu Bar Icon

    private func updateStatusIcon(for state: RecordingState) {
        guard let button = statusItem.button else { return }

        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let symbolName: String
            switch state {
            case .recording:
                symbolName = "waveform"
            case .autoPaused:
                symbolName = "waveform"
            case .manuallyPaused, .autoModeOff:
                symbolName = "mic.slash"
            case .permissionRequired, .error:
                symbolName = "exclamationmark.triangle"
            }

            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "EchoLog")?.withSymbolConfiguration(config) {
                let symSize = symbol.size
                let drawRect = NSRect(
                    x: (rect.width - symSize.width) / 2 - (state.isRecording ? 1.5 : 0),
                    y: (rect.height - symSize.height) / 2,
                    width: symSize.width,
                    height: symSize.height
                )

                // Tint the base glyph using label color so it adapts cleanly to dark/light menu bars
                let tintColor: NSColor
                switch state {
                case .recording:
                    tintColor = .labelColor
                case .autoPaused, .manuallyPaused, .autoModeOff:
                    tintColor = .secondaryLabelColor
                case .permissionRequired, .error:
                    tintColor = .systemOrange
                }

                let tinted = NSImage(size: symSize, flipped: false) { r in
                    symbol.draw(in: r)
                    tintColor.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: drawRect)
            }

            // Crisp live red indicator dot when actively recording
            if state.isRecording {
                let dotRect = NSRect(x: rect.width - 6.5, y: rect.height - 6.5, width: 5.5, height: 5.5)
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }

        image.isTemplate = !state.isRecording && {
            if case .permissionRequired = state { return false }
            if case .error = state { return false }
            return true
        }()
        button.image = image
        button.toolTip = "EchoLog · \(state.statusTitle)"
    }

    // MARK: - Library Window

    private func openLibraryWindow(destination: SidebarDestination) {
        navigationState.selection = destination

        if let existing = libraryWindow {
            NSApp.setActivationPolicy(.regular)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = LibraryWindowContainer(
            coordinator: coordinator,
            navigationState: navigationState,
            onToggleFloatingCaption: { [weak self] in
                self?.toggleFloatingCaptionPanel()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "EchoLog"
        window.titlebarAppearsTransparent = false
        window.contentViewController = hostingController
        window.center()
        window.setFrameAutosaveName("EchoLogLibraryWindow")
        window.isReleasedWhenClosed = false
        window.delegate = self

        libraryWindow = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Floating Live Caption Panel

    private func toggleFloatingCaptionPanel() {
        if let panel = floatingCaptionPanel {
            if panel.isVisible {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless()
            }
            return
        }

        let captionView = FloatingCaptionView(
            coordinator: coordinator,
            settings: coordinator.settings,
            transcriber: coordinator.transcriber,
            onOpenLiveWindow: { [weak self] in
                self?.openLibraryWindow(destination: .liveTranscript)
            },
            onClose: { [weak self] in
                self?.floatingCaptionPanel?.orderOut(nil)
            }
        )

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 148),
            styleMask: [.nonactivatingPanel, .resizable, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let hosting = NSHostingView(rootView: captionView.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting

        // Restore user's last dragged position, or default near bottom-center of main screen
        if !panel.setFrameUsingName("EchoLogFloatingCaptionPanel"), let screen = NSScreen.main {
            let vf = screen.visibleFrame
            let x = vf.midX - panel.frame.width / 2
            let y = vf.minY + 36
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.setFrameAutosaveName("EchoLogFloatingCaptionPanel")

        floatingCaptionPanel = panel
        panel.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed == libraryWindow {
            // Return cleanly to menu-bar-only mode when main window closes
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

@MainActor
private final class WindowNavigationState: ObservableObject {
    @Published var selection: SidebarDestination? = .allRecordings
}

private struct LibraryWindowContainer: View {
    @ObservedObject var coordinator: RecordingCoordinator
    @ObservedObject var navigationState: WindowNavigationState
    let onToggleFloatingCaption: () -> Void

    var body: some View {
        LibraryWindowView(
            coordinator: coordinator,
            settings: coordinator.settings,
            retention: coordinator.retentionManager,
            player: coordinator.playerController,
            transcriber: coordinator.transcriber,
            selection: $navigationState.selection,
            onToggleFloatingCaption: onToggleFloatingCaption
        )
    }
}
