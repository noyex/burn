import AppKit
import SwiftUI

@main
@MainActor
enum BurnMain {
    private static var delegate: AppDelegate?

    static func main() {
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
        BrandFont.register()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private var previewWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let preview = CommandLine.arguments.contains("--preview")
        let proxyDemo = preview && (CLIProxyDemo.requested != nil || CommandLine.arguments.contains("--proxy"))
        let proxyEnvironment = proxyDemo ? CLIProxyDemo.environment(CLIProxyDemo.requested ?? "connected") : .live()
        let model = AppModel(proxyEnvironment: proxyEnvironment)
        ThemeStore.shared.onChange = { [weak model] in model?.settingsChanged() }
        if proxyDemo {
            ThemeStore.shared.loadPreview()
        } else {
            ThemeStore.shared.start()
        }
        if preview {
            previewWindow = Self.makePreviewWindow(model: model)
        } else {
            statusItem = StatusItemController(model: model)
        }
        // A preview next to the installed app would save every copied image twice,
        // rewrite usage.sqlite with a different branch's schema, and updating it would replace the build it runs from.
        if !proxyDemo {
            model.start(capturingClipboard: !preview, checkingUpdates: !preview, importingUsage: !preview)
        }
    }

    /// Development aid: the popover content in a plain off-screen window that stays open,
    /// so it can be captured with `screencapture -l` and driven through Accessibility.
    private static func makePreviewWindow(model: AppModel) -> NSWindow {
        // No icon to hang under: the content sits at the window's top-left corner.
        let canvas = PanelCanvas()
        canvas.width = 0
        let host = NSHostingController(rootView: PopoverView(model: model, canvas: canvas))
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .fullSizeContentView]
        window.title = "Burn"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.baseNSColor
        if CommandLine.arguments.contains("--dark") { window.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--light") { window.appearance = NSAppearance(named: .aqua) }
        window.setFrameTopLeftPoint(NSPoint(x: -3000, y: 1000))
        window.orderFrontRegardless()
        return window
    }
}
