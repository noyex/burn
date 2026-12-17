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

    private var demo: PanelLayoutDemo.Sandbox?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let preview = args.contains("--preview")
        // `--proxy` opens Settings on the proxy page; in a preview it always talks to the demo proxy.
        let proxyDemo = preview && (CLIProxyDemo.requested != nil || args.contains("--proxy"))
        if preview, proxyDemo || args.contains("--layout-demo") || args.contains("--demo") || DemoAccounts.isOn {
            // Synthetic accounts, usage and layout in a temporary folder; nothing of the user's is
            // read or written. `--layout-demo` is a full layout with groups, `--demo` the classic
            // panel on made-up providers, `--demo-accounts`/`--demo-bar` synthetic bar accounts,
            // and `--proxy-demo=<state>` adds the demo proxy to either.
            let proxy = proxyDemo ? CLIProxyDemo.environment(CLIProxyDemo.requested ?? "connected") : nil
            Task {
                let demo: PanelLayoutDemo.Sandbox
                if args.contains("--layout-demo") {
                    demo = await PanelLayoutDemo.makeSandbox(proxy: proxy)
                } else if DemoAccounts.isOn {
                    demo = await DemoAccounts.makeSandbox(proxy: proxy)
                } else {
                    demo = await DemoData.makeSandbox(proxy: proxy)
                }
                self.demo = demo
                ThemeStore.shared.onChange = { [weak model = demo.model] in model?.settingsChanged() }
                if args.contains("--theme-file") { ThemeStore.shared.loadPreview() } else { ThemeStore.shared.start() }
                if let flag = args.firstIndex(of: "--render-bar"), let prefix = args.dropFirst(flag + 1).first {
                    await BarSnapshot.render(model: demo.model, prefix: prefix)
                    demo.discard()
                    exit(0)
                }
                if args.contains("--layout-demo") { demo.model.loadLayout() }
                if let flag = args.firstIndex(of: "--layout-screen"), let role = args.dropFirst(flag + 1).first,
                   let layout = demo.model.layout,
                   let screen = layout.profile.screens.first(where: { $0.builtInRole?.rawValue == role || $0.id == role }) {
                    layout.showScreen(screen.id)
                }
                if let flag = args.firstIndex(of: "--layout-width"),
                   let width = args.dropFirst(flag + 1).first.flatMap(Double.init) {
                    demo.model.layout?.setPanelWidth(width)
                }
                if let flag = args.firstIndex(of: "--layout-group"), let group = args.dropFirst(flag + 1).first {
                    demo.model.layoutDetail = .group(group)
                }
                if args.contains("--layout-classic") { demo.model.useClassicPanel() }
                if args.contains("--layout-edit") { demo.model.layout?.beginEditing() }
                previewWindow = Self.makePreviewWindow(model: demo.model)
            }
            return
        }
        let model = AppModel()
        ThemeStore.shared.onChange = { [weak model] in model?.settingsChanged() }
        ThemeStore.shared.start()
        if preview, let flag = args.firstIndex(of: "--render-bar"), let prefix = args.dropFirst(flag + 1).first {
            Task {
                await BarSnapshot.render(model: model, prefix: prefix)
                exit(0)
            }
            return
        }
        if preview {
            previewWindow = Self.makePreviewWindow(model: model)
        } else {
            statusItem = StatusItemController(model: model)
        }
        // A preview next to the installed app would save every copied image twice,
        // rewrite usage.sqlite with a different branch's schema, and updating it would replace the build it runs from.
        model.start(capturingClipboard: !preview, checkingUpdates: !preview, importingUsage: !preview)
    }

    func applicationWillTerminate(_ notification: Notification) {
        demo?.discard()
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
