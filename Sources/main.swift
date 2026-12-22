import AppKit
import Darwin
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
let requestURL = directory.appendingPathComponent("request")
let statusURL = directory.appendingPathComponent(blockID + ".json")

struct Request: Decodable {
  let path: String
  let revision: String
}

struct FileStamp: Equatable {
  let sec: Int
  let nsec: Int
  let ino: UInt64
  let size: Int64

  static func read(_ path: String) -> FileStamp? {
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    return FileStamp(sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec,
                     ino: st.st_ino, size: st.st_size)
  }
}

struct StatusKey: Equatable {
  let path: String
  let revision: String
  let loads: Int
  let visible: Bool
  let snapshotLoad: Int
  let width: Int
  let height: Int
  let error: String?
}

final class PathWatcher {
  private var source: DispatchSourceFileSystemObject?
  private var watchedPath: String?

  func watch(_ path: String, mask: DispatchSource.FileSystemEvent, handler: @escaping (DispatchSource.FileSystemEvent) -> Void) {
    if watchedPath == path && source != nil { return }
    stop()
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else { return }
    let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: .main)
    src.setEventHandler { handler(src.data) }
    src.setCancelHandler { close(fd) }
    src.resume()
    source = src
    watchedPath = path
  }

  func stop() {
    source?.cancel()
    source = nil
    watchedPath = nil
  }

  deinit { stop() }
}

func escapeHTMLAttribute(_ html: String) -> String {
  var out = [UInt8]()
  out.reserveCapacity(html.utf8.count + html.utf8.count / 16)
  for b in html.utf8 {
    switch b {
    case 0x26: out.append(contentsOf: [0x26, 0x61, 0x6d, 0x70, 0x3b])       // &amp;
    case 0x22: out.append(contentsOf: [0x26, 0x71, 0x75, 0x6f, 0x74, 0x3b]) // &quot;
    case 0x3c: out.append(contentsOf: [0x26, 0x6c, 0x74, 0x3b])             // &lt;
    default: out.append(b)
    }
  }
  return String(decoding: out, as: UTF8.self)
}

final class Panel: NSObject, WKNavigationDelegate {
  let id = blockID
  let session = sessionID
  let window = OverlayWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let web: WKWebView
  var visible = false
  var lastFrame = NSRect.zero
  var layoutKey: LayoutKey?
  var settleUntil: CFAbsoluteTime = 0
  var focusedInRex = false
  var pendingFocus = false
  let snapshot = TerminalSnapshot()
  var loaded = 0
  var current: Request?
  var fileStamp: FileStamp?
  var requestStamp: FileStamp?
  var cachedRequest: Request?
  var navigation: WKNavigation?
  var lastStatusKey: StatusKey?
  var readError: String?

  private let decoder = JSONDecoder()
  private let ioQueue = DispatchQueue(label: "rex-preview.io", qos: .userInitiated)
  private let requestDirWatcher = PathWatcher()
  private let htmlDirWatcher = PathWatcher()
  private let htmlFileWatcher = PathWatcher()
  private var checkWorkItem: DispatchWorkItem?
  private var loadGeneration = 0
  private var loading = false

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

  func startWatching() {
    requestDirWatcher.watch(directory.path, mask: .write) { [weak self] _ in
      self?.scheduleCheck()
    }
  }

  func scheduleCheck() {
    if checkWorkItem != nil { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.checkWorkItem = nil
      self.checkFile()
    }
    checkWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: item)
  }

  private func watchHTML(_ path: String) {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    htmlDirWatcher.watch(parent, mask: .write) { [weak self] _ in
      self?.scheduleCheck()
    }
    htmlFileWatcher.watch(path, mask: [.write, .extend, .attrib, .rename, .delete]) { [weak self] events in
      if events.contains(.delete) || events.contains(.rename) {
        self?.htmlFileWatcher.stop()
      }
      self?.scheduleCheck()
    }
  }

  func focus() {
    window.makeKey()
    window.makeFirstResponder(web)
  }

  func checkFile() {
    if let stamp = FileStamp.read(requestURL.path) {
      if stamp != requestStamp {
        if let data = try? Data(contentsOf: requestURL),
           let decoded = try? decoder.decode(Request.self, from: data) {
          requestStamp = stamp
          cachedRequest = decoded
        }
      }
    }
    guard let request = cachedRequest else { return }
    let stamp = FileStamp.read(request.path)
    watchHTML(request.path)
    guard request.revision != current?.revision || fileStamp != stamp else { return }
    current = request
    fileStamp = stamp
    loading = true

    loadGeneration += 1
    let gen = loadGeneration
    let path = request.path
    ioQueue.async { [weak self] in
      let url = URL(fileURLWithPath: path)
      guard let html = try? String(contentsOf: url, encoding: .utf8) else {
        DispatchQueue.main.async {
          guard let self, self.loadGeneration == gen else { return }
          self.loading = false
          self.fileStamp = nil
          self.readError = "Cannot read UTF-8 HTML at " + path
          self.publish()
        }
        return
      }
      let escaped = escapeHTMLAttribute(html)
      let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src 'self' about:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; form-action 'none'; base-uri 'none'">
        <style>body{margin:0}iframe{display:block;border:0;width:100%;height:100vh}</style>
        <iframe title="Preview" sandbox="allow-scripts allow-forms" srcdoc="\(escaped)"></iframe>
        """
      DispatchQueue.main.async {
        guard let self, self.loadGeneration == gen else { return }
        self.loading = false
        self.readError = nil
        self.navigation = self.web.loadHTMLString(page, baseURL: nil)
      }
    }
  }

  func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
    guard finished === navigation else { return }
    loaded += 1
    navigation = nil
    publish()
    snapshot.schedule(self, grid: tracker.grid)
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    fileStamp = nil
    scheduleCheck()
  }

  func publish() {
    let error = readError
    if error == nil && (loading || navigation != nil || loaded == 0) { return }
    let key = StatusKey(path: current?.path ?? "", revision: current?.revision ?? "",
                        loads: loaded, visible: visible, snapshotLoad: snapshot.renderedLoad,
                        width: Int(lastFrame.width), height: Int(lastFrame.height), error: error)
    guard key != lastStatusKey else { return }
    var state: [String: Any] = ["block": id, "pid": ProcessInfo.processInfo.processIdentifier, "path": key.path,
      "revision": key.revision, "loads": key.loads, "visible": key.visible,
      "snapshotLoad": key.snapshotLoad, "width": key.width, "height": key.height]
    state["error"] = error
    guard let bytes = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys) else { return }
    do {
      try bytes.write(to: statusURL, options: .atomic)
      lastStatusKey = key
    } catch { log(error.localizedDescription) }
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = Panel()
let tracker = Tracker()
panel.startWatching()
tracker.start()
tracker.refresh()
panel.checkFile()
let fallbackTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
  panel.checkFile()
}
fallbackTimer.tolerance = 0.5
NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyUp, .scrollWheel]) { event in
  panel.snapshot.schedule(panel, grid: tracker.grid)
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
  case "r": panel.fileStamp = nil; panel.checkFile()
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
