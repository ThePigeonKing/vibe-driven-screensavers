import AppKit

@main
enum LastConvoyPreviewMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = LastConvoyPreviewDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

private final class LastConvoyPreviewDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var saverView: LastConvoySaverView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Последний конвой — предпросмотр"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 220)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        installSaverView(isPreview: false)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { saverView?.stopAnimation() }
    func windowWillClose(_ notification: Notification) {
        saverView?.stopAnimation()
        saverView = nil
    }

    func windowDidMiniaturize(_ notification: Notification) { saverView?.stopAnimation() }
    func windowDidDeminiaturize(_ notification: Notification) { saverView?.startAnimation() }

    @objc private func showCompactPreview(_ sender: Any?) {
        window.setContentSize(NSSize(width: 420, height: 263))
        installSaverView(isPreview: true)
    }

    @objc private func showRegularPreview(_ sender: Any?) {
        window.setContentSize(NSSize(width: 1280, height: 800))
        installSaverView(isPreview: false)
    }

    @objc private func newConvoy(_ sender: Any?) {
        saverView?.artwork.model = ConvoySceneModel()
        saverView?.artwork.needsDisplay = true
    }

    @objc private func skipToBattle(_ sender: Any?) {
        saverView?.artwork.model.skipToBattle()
        saverView?.artwork.needsDisplay = true
    }

    private func installSaverView(isPreview: Bool) {
        guard saverView?.isPreview != isPreview,
              let view = LastConvoySaverView(frame: window.contentView?.bounds ?? .zero,
                                             isPreview: isPreview) else { return }
        if let previous = saverView {
            previous.stopAnimation()
            view.artwork.model = previous.artwork.model
        }
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        saverView = view
        if !window.isMiniaturized { view.startAnimation() }
    }

    private func installMenu() {
        let main = NSMenu()
        NSApp.mainMenu = main
        let applicationItem = NSMenuItem()
        main.addItem(applicationItem)
        let applicationMenu = NSMenu(title: "Последний конвой")
        applicationItem.submenu = applicationMenu
        applicationMenu.addItem(withTitle: "Завершить предпросмотр",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "Вид")
        viewItem.submenu = viewMenu
        let compactItem = viewMenu.addItem(withTitle: "Маленький предпросмотр",
                                           action: #selector(showCompactPreview(_:)), keyEquivalent: "1")
        compactItem.target = self
        let regularItem = viewMenu.addItem(withTitle: "Обычное окно",
                                           action: #selector(showRegularPreview(_:)), keyEquivalent: "2")
        regularItem.target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Новый конвой", action: #selector(newConvoy(_:)),
                         keyEquivalent: "3").target = self
        viewMenu.addItem(withTitle: "Перейти к бою", action: #selector(skipToBattle(_:)),
                         keyEquivalent: "4").target = self
        viewMenu.addItem(.separator())
        let fullScreenItem = viewMenu.addItem(withTitle: "Полный экран",
                                              action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreenItem.keyEquivalentModifierMask = [.control, .command]
    }
}
