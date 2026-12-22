import AppKit
import WebKit

// The helper runs as the split's foreground process, one per preview.
guard CommandLine.arguments.count == 4,
      let inheritedID = ProcessInfo.processInfo.environment["REX_BLOCK"] else {
  print("Launch this helper with rex-preview open FILE")
  exit(1)
}
let blockID = inheritedID
let rexBin = CommandLine.arguments[1]
let sessionID = CommandLine.arguments[2]
let directory = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let statusURL = directory.appendingPathComponent(blockID + ".json")

struct Request: Decodable {
  let path: String
  let revision: String
}

final class Panel: NSObject, WKNavigationDelegate {
  let id = blockID
  let session = sessionID
  let window = OverlayWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let web: WKWebView
  var visible = false
  var lastFrame = NSRect.zero
  var layoutKey = ""
  var settleUntil = Date.distantPast
  var focusedInRex = false
  var pendingFocus = false
  let snapshot = TerminalSnapshot()
  var loaded = 0
  var current: Request?
  var modified: Date?
  var navigation: WKNavigation?
  var lastStatus: Data?
  var readError: String?

  override init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    web = WKWebView(frame: .zero, configuration: config)
    super.init()
    web.navigationDelegate = self
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.hasShadow = false
    window.backgroundColor = .clear
    window.isOpaque = false
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    window.contentView = web
    web.wantsLayer = true
    web.layer?.masksToBounds = true
  }

  func focus() {
    window.makeKey()
    window.makeFirstResponder(web)
  }

  func checkFile() {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("request")),
          let request = try? JSONDecoder().decode(Request.self, from: data) else { return }
    let url = URL(fileURLWithPath: request.path)
    let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    guard request.revision != current?.revision || modified != date else { return }
    guard let html = try? String(contentsOf: url, encoding: .utf8) else {
      modified = nil
      readError = "Cannot read UTF-8 HTML at " + request.path
      return
    }
    readError = nil
    current = request
    modified = date
    let escaped = html.replacingOccurrences(of: "&", with: "&amp;")
                      .replacingOccurrences(of: "\"", with: "&quot;")
                      .replacingOccurrences(of: "<", with: "&lt;")
    let page = """
      <!doctype html><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src 'self' about:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; form-action 'none'; base-uri 'none'">
      <style>body{margin:0}iframe{display:block;border:0;width:100%;height:100vh}</style>
      <iframe title="Preview" sandbox="allow-scripts allow-forms" srcdoc="\(escaped)"></iframe>
      """
    navigation = web.loadHTMLString(page, baseURL: nil)
  }

  func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
    guard finished === navigation else { return }
    loaded += 1
    snapshot.schedule()
    navigation = nil
    publish()
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    modified = nil
  }

  func publish() {
    let error = readError
    if error == nil && (navigation != nil || loaded == 0) { return }
    var state: [String: Any] = ["block": id, "pid": ProcessInfo.processInfo.processIdentifier, "path": current?.path ?? "",
      "revision": current?.revision ?? "", "loads": loaded, "visible": visible,
      "snapshotLoad": snapshot.renderedLoad,
      "width": Int(lastFrame.width), "height": Int(lastFrame.height)]
    state["error"] = error
    guard let bytes = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys),
          bytes != lastStatus else { return }
    do {
      try bytes.write(to: statusURL, options: .atomic)
      lastStatus = bytes
    } catch { log(error.localizedDescription) }
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = Panel()
let tracker = Tracker()
tracker.start()
tracker.refresh()
panel.checkFile()
Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
  panel.checkFile()
  panel.publish()
  panel.snapshot.update(panel, grid: tracker.grid)
}
NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyUp, .scrollWheel]) { event in
  panel.snapshot.schedule()
  return event
}
// Clicking the preview doesn't activate anything, so bring Rex forward if it's behind.
NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
  if !Rex.isActive {
    Rex.activate()
    // Rex makes its own window key as it activates. Take the keyboard after that.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if panel.visible { panel.focus() } }
  }
  return event
}
NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
  guard event.modifierFlags.contains(.command) else { return event }
  switch event.charactersIgnoringModifiers {
  case "w": app.terminate(nil)
  case "r": panel.modified = nil
  case "a": app.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
  case "v": app.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
  case "c": app.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
  case "x": app.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
  default: return event
  }
  return nil
}
NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                       object: nil, queue: .main) { _ in
  if let events = tracker.eventsProcess, events.isRunning { events.terminate() }
  try? FileManager.default.removeItem(at: statusURL)
}
signal(SIGHUP, SIG_IGN)
let hangup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
hangup.setEventHandler { app.terminate(nil) }
hangup.resume()
app.run()
