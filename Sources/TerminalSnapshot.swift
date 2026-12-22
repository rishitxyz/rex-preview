import ImageIO
import WebKit

// Window captures see the Rex terminal behind our separate interactive window.
// Paint a still there after changes, without streaming animation frames.
final class TerminalSnapshot {
  private(set) var renderedLoad = 0
  private var pending = true
  private var busy = false
  private var size = CGSize.zero
  private var cells = CGSize.zero
  private var scheduledWork: DispatchWorkItem?
  private var lastPixelHash: UInt64?
  private var lastDrawnCells = CGSize.zero

  func schedule(_ panel: Panel, grid: Rex.Grid?) {
    pending = true
    scheduledWork?.cancel()
    let work = DispatchWorkItem { [weak self, weak panel] in
      guard let self, let panel else { return }
      self.scheduledWork = nil
      self.captureIfNeeded(panel, grid: grid ?? tracker.grid)
    }
    scheduledWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
  }

  func update(_ panel: Panel, grid: Rex.Grid?) {
    guard panel.visible, panel.loaded > 0, panel.navigation == nil, let grid,
          grid.columns > 0, grid.rows > 0 else { return }
    let bounds = panel.web.bounds.size
    let target = CGSize(width: grid.columns, height: grid.rows)
    if size != bounds || cells != target {
      size = bounds
      cells = target
      schedule(panel, grid: grid)
      return
    }
    if pending && scheduledWork == nil && !busy {
      captureIfNeeded(panel, grid: grid)
    }
  }

  private func captureIfNeeded(_ panel: Panel, grid: Rex.Grid?) {
    guard pending, !busy, panel.visible, panel.loaded > 0, panel.navigation == nil, let grid,
          grid.columns > 0, grid.rows > 0 else { return }
    let bounds = panel.web.bounds.size
    let target = CGSize(width: grid.columns, height: grid.rows)
    size = bounds
    cells = target
    pending = false
    busy = true
    let load = panel.loaded
    let prevHash = lastPixelHash
    let prevCells = lastDrawnCells
    let config = WKSnapshotConfiguration()
    config.snapshotWidth = NSNumber(value: min(bounds.width, 2048 / panel.window.backingScaleFactor))
    panel.web.takeSnapshot(with: config) { [weak self, weak panel] image, _ in
      guard let self, let panel else { return }
      guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        self.busy = false
        log("WebKit could not capture the terminal snapshot")
        return
      }
      DispatchQueue.global(qos: .utility).async {
        let hash = Self.hashPixels(cg)
        if let hash, hash == prevHash && target == prevCells {
          DispatchQueue.main.async {
            self.busy = false
            self.renderedLoad = load
            panel.publish()
            if self.pending { self.captureIfNeeded(panel, grid: tracker.grid) }
          }
          return
        }
        guard let png = Self.encodePNG(cg) else {
          DispatchQueue.main.async {
            self.busy = false
            if self.pending { self.captureIfNeeded(panel, grid: tracker.grid) }
          }
          return
        }
        do {
          try Self.draw(png, columns: Int(target.width), rows: Int(target.height))
          DispatchQueue.main.async {
            self.busy = false
            self.lastPixelHash = hash
            self.lastDrawnCells = target
            self.renderedLoad = load
            panel.publish()
            if self.pending { self.captureIfNeeded(panel, grid: tracker.grid) }
          }
        } catch {
          log("Could not write terminal snapshot: \(error)")
          DispatchQueue.main.async {
            self.busy = false
            if self.pending { self.captureIfNeeded(panel, grid: tracker.grid) }
          }
        }
      }
    }
  }

  private static func hashPixels(_ cg: CGImage) -> UInt64? {
    guard let cfData = cg.dataProvider?.data else { return nil }
    let length = CFDataGetLength(cfData)
    guard let ptr = CFDataGetBytePtr(cfData) else { return nil }
    var h: UInt64 = 14695981039346656037
    h ^= UInt64(cg.width); h &*= 1099511628211
    h ^= UInt64(cg.height); h &*= 1099511628211
    h ^= UInt64(cg.bytesPerRow); h &*= 1099511628211
    let raw = UnsafeRawBufferPointer(start: ptr, count: length)
    var offset = 0
    while offset + 8 <= length {
      h ^= raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
      h &*= 1099511628211
      offset += 8
    }
    while offset < length {
      h ^= UInt64(raw[offset])
      h &*= 1099511628211
      offset += 1
    }
    return h
  }

  private static func encodePNG(_ cg: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
  }

  private static func draw(_ png: Data, columns: Int, rows: Int) throws {
    // Kitty graphics packets carry at most 4096 base64 characters each.
    let payload = png.base64EncodedData()
    let chunks = (payload.count + 4095) / 4096
    var frame = Data()
    frame.reserveCapacity(payload.count + chunks * 48 + 32)
    frame.append(contentsOf: "\u{1b}[?25l\u{1b}[H".utf8)
    for offset in stride(from: 0, to: payload.count, by: 4096) {
      let end = min(offset + 4096, payload.count)
      let options = offset == 0 ? "a=T,f=100,i=1,p=1,c=\(columns),r=\(rows),C=1,q=2," : ""
      frame.append(contentsOf: "\u{1b}_G\(options)m=\(end < payload.count ? 1 : 0);".utf8)
      frame.append(payload[offset..<end])
      frame.append(contentsOf: "\u{1b}\\".utf8)
    }
    try FileHandle.standardOutput.write(contentsOf: frame)
  }
}
