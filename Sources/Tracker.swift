// Adapted from RexWeb 1869542 by Jordan Coeyman. See LICENSE-RexWeb.
import AppKit

struct Insets: Equatable {
  var top, left, right, bottom, gap, header, radius: Double
  var floatHeader = 36.0
  var floatTop = 38.0, floatLeft = 0.0, floatRight = 0.0
}

enum RexChrome {
  static let domain = "com.superlogical.rex" as CFString

  static func value(_ key: String) -> Any? {
    CFPreferencesCopyAppValue("Workspace.\(key)" as CFString, domain)
  }

  static func read() -> Insets {
    CFPreferencesAppSynchronize(domain)
    let compact = value("paneDensity") as? String == "compact"
    let e = compact ? 0.0 : 8.0
    var i = compact
      ? Insets(top: 41, left: e, right: e, bottom: e, gap: 2, header: 35, radius: 0)
      : Insets(top: 46, left: e, right: e, bottom: e, gap: 8, header: 36, radius: 10)
    let headers = value("paneHeaderVisibility") as? String
      ?? (((value("showsPaneHeaders") as? NSNumber)?.boolValue ?? true) ? "always" : "never")
    if headers != "always" { i.header = 0; i.floatHeader = 0 }
    let toolbar = value("toolbarBehavior") as? String ?? "alwaysShow"
    i.floatTop = i.top - e
    if value("tabStyle") as? String != "vertical", toolbar != "alwaysShow" { i.top = e; i.floatTop = 0 }
    if value("tabStyle") as? String == "vertical" {
      i.top = e
      i.floatTop = 38
      let collapsed = (value("sidebarCollapsed") as? NSNumber)?.boolValue ?? false
      if !collapsed {
        let w = (value("sidebarWidth") as? NSNumber)?.doubleValue ?? 0
        if value("sidebarPosition") as? String == "right" { i.right = w; i.floatRight = w } else { i.left = w; i.floatLeft = w; i.floatTop = 0 }
      }
    }
    return i
  }
}

func log(_ s: String) {
  FileHandle.standardError.write(("[rex-preview] " + s + "\n").data(using: .utf8)!)
}

enum Rex {
  static let queue = DispatchQueue(label: "rex-preview.rex", attributes: .concurrent)

  static var isActive: Bool {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.hasPrefix("com.superlogical.rex") == true
  }

  static func activate() {
    NSWorkspace.shared.runningApplications
      .first { $0.bundleIdentifier?.hasPrefix("com.superlogical.rex") == true && $0.activationPolicy == .regular }?
      .activate()
  }

  @discardableResult
  static func run(_ args: [String]) -> Data? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: rexBin)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { log("rex failed: \(error)"); return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? data : nil
  }

  static func view(_ session: String) -> [String: Any]? {
    let args = String(data: try! JSONSerialization.data(withJSONObject: ["session_id": session]), encoding: .utf8)!
    guard let data = run(["api", "call", "session.view", args]) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
  struct Grid { let columns, rows, cellWidth, cellHeight: Double }

  static func size(block: String, session: String) -> (displayed: Bool, grid: Grid?)? {
    guard let data = run(["block", "call", "-s", session, "-b", block, "size"]),
          let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let shown = !((o["desired"] as? [Any]) ?? []).isEmpty
    func n(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
    guard let c = n("columns"), let r = n("rows"), let w = n("cell_width_px"), let h = n("cell_height_px") else { return (shown, nil) }
    return (shown, Grid(columns: c, rows: r, cellWidth: w, cellHeight: h))
  }
}

// Takes the keyboard without deactivating Rex, so Rex keeps its focused look.
final class OverlayWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

struct RexWindow { let number: Int; let name: String; let bounds: CGRect }
struct ScreenWindow { let number, layer: Int; let alpha: Double; let bounds: CGRect }

final class Tracker {
  var view: [String: Any]?
  var displayed = false
  var grid: Rex.Grid?
  var windowSession: [Int: String] = [:]
  var pendingPair: (Int, String)?
  var focusedSession: String?
  var refreshing = false
  var dirty = false
  var eventsProcess: Process?
  var insets = RexChrome.read()

  func start() {
    Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      self?.insets = RexChrome.read()
      self?.learnWindows()
    }
    Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() }
    startEvents()
  }

  func startEvents() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: rexBin)
    p.arguments = ["events", "--all", "--json"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    out.fileHandleForReading.readabilityHandler = { [weak self] h in
      let d = h.availableData
      if d.isEmpty { return }
      DispatchQueue.main.async { self?.refresh() }
    }
    p.terminationHandler = { [weak self] _ in
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.startEvents() }
    }
    do { try p.run(); eventsProcess = p } catch { log("events failed: \(error)") }
  }

  func refresh() {
    if refreshing { dirty = true; return }
    refreshing = true
    let session = panel.session, id = panel.id
    Rex.queue.async {
      let next = Rex.view(session)
      let size = Rex.size(block: id, session: session)
      DispatchQueue.main.async {
        self.refreshing = false
        self.displayed = size?.displayed ?? false
        self.grid = size?.grid
        self.view = next
        if let next, !Tracker.allBlockIDs(next).contains(id) { NSApp.terminate(nil) }
        if self.dirty { self.dirty = false; self.refresh() }
      }
    }
  }

  static func allBlockIDs(_ v: [String: Any]) -> [String] {
    var out: [String] = []
    for w in v["windows"] as? [[String: Any]] ?? [] {
      for l in w["layers"] as? [[String: Any]] ?? [] {
        for b in l["blocks"] as? [[String: Any]] ?? [] { if let id = b["block_id"] as? String { out.append(id) } }
      }
    }
    return out
  }

  static func rexWindows() -> (rex: [RexWindow], order: [ScreenWindow]) {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var rex: [RexWindow] = []
    var order: [ScreenWindow] = []
    for w in list {
      guard let n = w[kCGWindowNumber as String] as? Int else { continue }
      let owner = w[kCGWindowOwnerName as String] as? String ?? ""
      let layer = w[kCGWindowLayer as String] as? Int ?? 0
      let frame = (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
      order.append(ScreenWindow(number: n, layer: layer, alpha: w[kCGWindowAlpha as String] as? Double ?? 1, bounds: frame))
      guard layer == 0, owner == "Rex" || owner.hasPrefix("Rex ") else { continue }
      guard frame.width > 200, frame.height > 200 else { continue }
      rex.append(RexWindow(number: n, name: w[kCGWindowName as String] as? String ?? "", bounds: frame))
    }
    // Rex's popovers, such as the session switcher, are unnamed windows inside a
    // Rex window. Leave them out, or the preview gets fitted into one.
    let named = rex.contains { !$0.name.isEmpty }
    let windows = rex.enumerated().filter { i, w in
      !w.name.isEmpty || (!named && !rex[(i + 1)...].contains { $0.bounds.contains(w.bounds) })
    }.map(\.element)
    return (windows, order)
  }

  static func placement(of id: String, in view: [String: Any]) -> (rect: CGRect, floating: Bool)? {
    guard let active = view["active_window_id"] as? String,
          let windows = view["windows"] as? [[String: Any]],
          let win = windows.first(where: { w in
            (w["layers"] as? [[String: Any]] ?? []).contains { l in
              (l["blocks"] as? [[String: Any]] ?? []).contains { $0["block_id"] as? String == id }
            }
          }),
          win["window_id"] as? String == active else { return nil }
    if let z = win["zoomed_block_id"] as? String, !z.isEmpty {
      return z == id ? (CGRect(x: 0, y: 0, width: 1, height: 1), false) : nil
    }
    for l in win["layers"] as? [[String: Any]] ?? [] {
      if let r = find(id, in: l["layout"]) {
        if l["kind"] as? String == "tiled" { return (r, false) }
        if (l["state"] as? String) == "minimized" { return nil }
        return (r, true)
      }
    }
    return nil
  }

  static func rect(_ any: Any?) -> CGRect? {
    guard let a = any as? [NSNumber], a.count == 4 else { return nil }
    return CGRect(x: a[0].doubleValue, y: a[1].doubleValue, width: a[2].doubleValue, height: a[3].doubleValue)
  }

  static func find(_ id: String, in node: Any?) -> CGRect? {
    if let d = node as? [String: Any] {
      if d["block_id"] as? String == id { return rect(d["rect"]) }
      for (_, v) in d { if let r = find(id, in: v) { return r } }
    } else if let a = node as? [Any] {
      for v in a { if let r = find(id, in: v) { return r } }
    }
    return nil
  }

  static func focused(in view: [String: Any]) -> String? {
    guard let active = view["active_window_id"] as? String,
          let w = (view["windows"] as? [[String: Any]])?.first(where: { $0["window_id"] as? String == active }) else { return nil }
    return w["focused_block_id"] as? String
  }

  func tick() {
    let p = panel
    let (rexWins, order) = Tracker.rexWindows()
    let rexActive = Rex.isActive
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0

    guard displayed, let v = view, let place = Tracker.placement(of: p.id, in: v) else { hide(p); return }
    let ins = insets
    let frac = place.rect
    guard let rw = window(for: p, place, v, rexWins, primaryHeight) else { hide(p); return }

    let key = "\(frac) \(place.floating) \(ins) \(rw.number)"
    if key != p.layoutKey {
      p.layoutKey = key
      p.settleUntil = Date().addingTimeInterval(0.4)
      if p.window.isKeyWindow { p.pendingFocus = true }
    }
    if Date() < p.settleUntil { hide(p); return }
    let (body, radius) = Tracker.body(frac, floating: place.floating, in: rw.bounds, ins)
    if let l = p.window.contentView?.layer, l.cornerRadius != CGFloat(radius) { l.cornerRadius = CGFloat(radius) }
    guard body.width > 20, body.height > 20 else { hide(p); return }
    let x0 = (body.minX).rounded(.up), x1 = (body.maxX).rounded(.down)
    let y0 = (body.minY).rounded(.up), y1 = (body.maxY).rounded(.down)
    let ns = NSRect(x: x0, y: primaryHeight - y1, width: x1 - x0, height: y1 - y0)
    if ns != p.lastFrame { p.window.setFrame(ns, display: true); p.lastFrame = ns }

    let mine = p.window.windowNumber
    let iMine = order.firstIndex { $0.number == mine }, iRex = order.firstIndex { $0.number == rw.number }
    // Every click in Rex raises its window. At the same level that puts it over
    // the preview until the next tick, so float unless something covers us.
    let frame = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    let covered = order.prefix(iRex ?? 0).contains {
      $0.number != mine && $0.layer == 0 && $0.alpha > 0 && $0.bounds.intersects(frame)
    }
    let floating = rexActive && !covered
    let level: NSWindow.Level = floating ? .floating : .normal
    let changed = p.window.level != level
    if changed { p.window.level = level }
    let stacked = iMine.flatMap { m in iRex.map { floating ? m < $0 : m + 1 == $0 } } ?? false
    if !p.visible || changed || !stacked { p.window.order(.above, relativeTo: rw.number) }
    p.visible = true
    if p.pendingFocus {
      p.pendingFocus = false
      if rexActive { p.focus() }
    }

    let isFocused = Tracker.focused(in: v) == p.id
    if isFocused && !p.focusedInRex && rexActive {
      p.focus()
    } else if !isFocused && p.focusedInRex && p.window.isKeyWindow && rexActive {
      // Rex moved focus to another pane. Rex is already active, so only taking
      // the panel off screen gives its window the keyboard back.
      p.window.orderOut(nil)
      p.window.order(.above, relativeTo: rw.number)
    }
    p.focusedInRex = isFocused
  }

  func learnWindows() {
    let wins = Tracker.rexWindows().rex
    let live = Set(wins.map(\.number))
    windowSession = windowSession.filter { live.contains($0.key) }
    focusedSession = (RexChrome.value("lastFocusedSession") as? Data)
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["sessionID"] as? String
    guard Rex.isActive, let front = wins.first, let session = focusedSession else { pendingPair = nil; return }
    if let p = pendingPair, p.0 == front.number, p.1 == session {
      windowSession = windowSession.filter { $0.value != session }
      windowSession[front.number] = session
    }
    pendingPair = (front.number, session)
  }

  func window(for p: Panel, _ place: (rect: CGRect, floating: Bool), _ v: [String: Any], _ rexWins: [RexWindow], _ primaryHeight: CGFloat) -> RexWindow? {
    let label = v["label"] as? String ?? ""
    if let w = rexWins.first(where: { !$0.name.isEmpty && ($0.name == label || $0.name.hasSuffix(" - \(label)")) }) { return w }
    if let w = rexWins.first(where: { windowSession[$0.number] == p.session }) { return w }
    guard p.session == focusedSession else { return nil }
    let free = rexWins.filter { windowSession[$0.number] == nil }
    if free.count == 1 { return free[0] }
    guard free.count > 1, let g = grid else { return nil }
    let ranked = free.map { ($0, score($0)) }.sorted { $0.1 < $1.1 }
    return ranked[1].1 - ranked[0].1 > 2 ? ranked[0].0 : nil
    func score(_ w: RexWindow) -> Double {
      let body = Tracker.body(place.rect, floating: place.floating, in: w.bounds, insets).body
      let s = Tracker.scale(at: w.bounds, primaryHeight: primaryHeight)
      return abs(body.width - g.columns * g.cellWidth / s) + abs(body.height - g.rows * g.cellHeight / s)
    }
  }

  static func body(_ frac: CGRect, floating: Bool, in b: CGRect, _ ins: Insets) -> (body: CGRect, radius: Double) {
    let area = floating
      ? CGRect(x: b.minX + ins.floatLeft, y: b.minY + ins.floatTop,
               width: b.width - ins.floatLeft - ins.floatRight, height: b.height - ins.floatTop)
      : CGRect(x: b.minX + ins.left, y: b.minY + ins.top,
               width: b.width - ins.left - ins.right, height: b.height - ins.top - ins.bottom)
    var card = CGRect(x: area.minX + frac.minX * area.width, y: area.minY + frac.minY * area.height,
                      width: frac.width * area.width, height: frac.height * area.height)
    var header = ins.header, radius = ins.radius
    if floating {
      card = card.insetBy(dx: 2, dy: 2)
      header = ins.floatHeader; radius = 10
    } else {
      let g = ins.gap / 2, eps = 0.001
      if frac.minX > eps { card.origin.x += g; card.size.width -= g }
      if frac.maxX < 1 - eps { card.size.width -= g }
      if frac.minY > eps { card.origin.y += g; card.size.height -= g }
      if frac.maxY < 1 - eps { card.size.height -= g }
    }
    return (CGRect(x: card.minX, y: card.minY + header, width: card.width, height: card.height - header), radius)
  }

  static func scale(at r: CGRect, primaryHeight: CGFloat) -> Double {
    let center = NSPoint(x: r.midX, y: primaryHeight - r.midY)
    return Double(NSScreen.screens.first { $0.frame.contains(center) }?.backingScaleFactor ?? 2)
  }

  func hide(_ p: Panel) {
    if p.visible { p.window.orderOut(nil); p.visible = false }
  }
}
