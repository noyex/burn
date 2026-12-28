import AppKit
import SwiftUI

@main
@MainActor
enum BurnMain {
    private static var delegate: AppDelegate?

    static func main() {
        let launchMode: LaunchMode
        do {
            launchMode = try PreviewLaunch.parse(arguments: CommandLine.arguments)
        } catch {
            fputs("Burn: \(error.localizedDescription)\n", stderr)
            exit(2)
        }
        if CommandLine.arguments.contains("--dump") {
            Task {
                await runDebugDump()
                exit(0)
            }
            RunLoop.main.run()
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-theme") {
            exit(runCheckTheme(CommandLine.arguments.dropFirst(flag + 1).first))
        }
        if CommandLine.arguments.contains("--verify-t3") {
            runVerifyT3()
            exit(0)
        }
        if CommandLine.arguments.contains("--import") {
            Task {
                await runDebugImport()
                exit(0)
            }
            RunLoop.main.run()
            return
        }
        if case .preview = launchMode {
            PreviewRuntime.isIsolated = true
        }
        BrandFont.register()
        let app = NSApplication.shared
        let delegate = AppDelegate(launchMode: launchMode)
        self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launchMode: LaunchMode
    private var statusItem: StatusItemController?
    private var previewWindow: NSWindow?
    private let wrappedWindow = WrappedWindowController()
    private var sandbox: PreviewRuntime.Sandbox?
    private var appModel: AppModel?
    /// `.burn` files double-clicked in Finder before `applicationDidFinishLaunching` finished wiring the model.
    private var pendingOpenedURLs: [URL] = []

    init(launchMode: LaunchMode) {
        self.launchMode = launchMode
        super.init()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let burnURLs = urls.filter(BurnNativeFileIO.isBurnFileURL)
        guard !burnURLs.isEmpty else { return }
        if let appModel {
            appModel.burnFiles.receiveOpenedURLs(burnURLs)
        } else {
            pendingOpenedURLs.append(contentsOf: burnURLs)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch launchMode {
        case .preview(let config):
            Task {
                do {
                    let sandbox = try await PreviewRuntime.bootstrap(config, themeStore: .shared)
                    self.sandbox = sandbox
                    if let prefix = config.renderBarPrefix {
                        try await BarSnapshot.render(model: sandbox.model, prefix: prefix)
                        sandbox.discard()
                        self.sandbox = nil
                        exit(0)
                    }
                    if let prefix = config.renderWrappedPrefix, let report = sandbox.model.wrappedFixture {
                        try WrappedSnapshot.render(report, prefix: prefix, scheme: config.appearance == .dark ? .dark : .light)
                        sandbox.discard()
                        self.sandbox = nil
                        exit(0)
                    }
                    self.appModel = sandbox.model
                    if let burnFile = config.openBurnFile {
                        sandbox.model.burnFiles.openFile(at: burnFile)
                    }
                    deliverPendingOpenedFiles(to: sandbox.model)
                    previewWindow = Self.makePreviewWindow(model: sandbox.model, config: config)
                    let appearance = previewWindow?.appearance
                    sandbox.model.onOpenWrapped = { [weak self, weak model = sandbox.model] in
                        if let model { self?.wrappedWindow.show(model, appearance: appearance) }
                    }
                    if config.wrapped { sandbox.model.onOpenWrapped?() }
                } catch {
                    fputs("Burn: \(error.localizedDescription)\n", stderr)
                    self.sandbox?.discard()
                    self.sandbox = nil
                    exit(1)
                }
            }
        case .normal:
            let model = AppModel()
            self.appModel = model
            ThemeStore.shared.onChange = { [weak model] in model?.settingsChanged() }
            ThemeStore.shared.start()
            let controller = StatusItemController(model: model)
            statusItem = controller
            model.burnFiles.onRequestPresentation = { [weak controller] in
                controller?.openForImport()
            }
            deliverPendingOpenedFiles(to: model)
            model.start(capturingClipboard: true, checkingUpdates: true, importingUsage: true)
        }
    }

    private func deliverPendingOpenedFiles(to model: AppModel) {
        let queued = pendingOpenedURLs
        pendingOpenedURLs.removeAll()
        model.burnFiles.receiveOpenedURLs(queued)
    }

    func applicationWillTerminate(_ notification: Notification) {
        sandbox?.discard()
        sandbox = nil
    }

    /// Development aid: the popover content in a plain off-screen window that stays open,
    /// so it can be captured with `screencapture -l` and driven through Accessibility.
    private static func makePreviewWindow(model: AppModel, config: PreviewConfiguration) -> NSWindow {
        // No icon to hang under: the content sits at the window's top-left corner.
        let canvas = PanelCanvas()
        canvas.width = 0
        let host = NSHostingController(rootView: PopoverView(model: model, canvas: canvas, previewConfig: config))
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .fullSizeContentView]
        window.title = "Burn"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.baseNSColor
        if config.appearance == .dark { window.appearance = NSAppearance(named: .darkAqua) }
        if config.appearance == .light { window.appearance = NSAppearance(named: .aqua) }
        window.setFrameTopLeftPoint(NSPoint(x: -3000, y: 1000))
        window.orderFrontRegardless()
        return window
    }
}
