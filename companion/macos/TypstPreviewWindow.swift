import AppKit
import Foundation
import WebKit

final class PreviewWebView: WKWebView {
    var onTogglePin: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "w":
            window?.close()
            return true
        case "r":
            reload()
            return true
        case "=", "+":
            pageZoom = min(pageZoom + 0.1, 3.0)
            return true
        case "-":
            pageZoom = max(pageZoom - 0.1, 0.4)
            return true
        case "0":
            pageZoom = 1.0
            return true
        case "p":
            let op = printOperation(with: NSPrintInfo.shared)
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            if let win = window {
                op.runModal(for: win, delegate: nil, didRun: nil, contextInfo: nil)
            }
            return true
        case "t":
            onTogglePin?()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

@MainActor
final class CompanionAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    private let targetURL: URL
    private let windowTitle: String
    private let parentPid: pid_t?
    private let tileRight: Bool

    private var window: NSWindow?
    private var webView: PreviewWebView?
    private var parentSource: DispatchSourceProcess?
    private var raiseSource: DispatchSourceSignal?
    private var pinned = false

    init(url: URL, title: String, parentPid: pid_t?, tileRight: Bool) {
        self.targetURL = url
        self.windowTitle = title
        self.parentPid = parentPid
        self.tileRight = tileRight
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        watchParent()
        watchRaiseSignal()

        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 100, y: 100, width: 1200, height: 800)

        let rect: NSRect
        if tileRight {
            let width = floor(screenFrame.width * 0.48)
            rect = NSRect(
                x: screenFrame.maxX - width,
                y: screenFrame.minY,
                width: width,
                height: screenFrame.height
            )
        } else {
            rect = NSRect(
                x: screenFrame.midX - 420,
                y: screenFrame.midY - 360,
                width: 840,
                height: 720
            )
        }

        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        win.title = windowTitle
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            win.standardWindowButton(button)?.isHidden = true
        }
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("TypstPreviewWindow")

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let wv = PreviewWebView(frame: win.contentView?.bounds ?? rect, configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.onTogglePin = { [weak self] in
            self?.togglePin()
        }

        win.contentView = wv
        self.window = win
        self.webView = wv

        // Order front without stealing keyboard focus from Zed.
        win.orderFront(nil)
        wv.load(URLRequest(url: targetURL))
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Tinymist's HTTP server may still be binding; retry briefly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.webView?.load(URLRequest(url: self.targetURL))
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: targetURL))
    }

    private func watchRaiseSignal() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            guard let win = self?.window else { return }
            win.deminiaturize(nil)
            win.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
        }
        source.resume()
        self.raiseSource = source
    }

    private func togglePin() {
        pinned.toggle()
        window?.level = pinned ? .floating : .normal
        window?.title = pinned ? "\(windowTitle) [Pinned]" : windowTitle
    }

    private func watchParent() {
        guard let pid = parentPid, pid > 1 else { return }
        if kill(pid, 0) != 0 {
            NSApp.terminate(nil)
            return
        }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler {
            NSApp.terminate(nil)
        }
        source.resume()
        self.parentSource = source
    }
}

struct CliArgs {
    var url: URL
    var title: String = "Typst Preview"
    var parentPid: pid_t? = nil
    var tileRight: Bool = true
}

func parseArgs() -> CliArgs? {
    var args = CommandLine.arguments.dropFirst().makeIterator()
    var urlStr: String?
    var title = "Typst Preview"
    var parentPid: pid_t?
    var tileRight = true

    while let arg = args.next() {
        switch arg {
        case "--url":
            urlStr = args.next()
        case "--title":
            if let t = args.next(), !t.isEmpty { title = t }
        case "--parent-pid":
            if let p = args.next(), let n = Int32(p) { parentPid = n }
        case "--no-tile":
            tileRight = false
        case "--help", "-h":
            print("Usage: typst-preview-window --url <http://127.0.0.1:PORT> [--parent-pid <PID>] [--title <TITLE>] [--no-tile]")
            exit(0)
        default:
            break
        }
    }

    guard let raw = urlStr, let url = URL(string: raw),
          url.scheme == "http",
          let host = url.host, (host == "127.0.0.1" || host == "localhost") else {
        fputs("typst-preview-window: valid --url http://127.0.0.1:<port> is required\n", stderr)
        return nil
    }
    return CliArgs(url: url, title: title, parentPid: parentPid, tileRight: tileRight)
}

@MainActor
func runApp() {
    guard let parsed = parseArgs() else { exit(2) }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = CompanionAppDelegate(
        url: parsed.url,
        title: parsed.title,
        parentPid: parsed.parentPid,
        tileRight: parsed.tileRight
    )
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}

MainActor.assumeIsolated {
    runApp()
}
