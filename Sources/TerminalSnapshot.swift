import WebKit

// Window captures see the Rex terminal behind our separate interactive window.
// Paint a still there after changes, without streaming animation frames.
final class TerminalSnapshot {
  private(set) var renderedLoad = 0
  private var deadline = Date()
  private var pending = true
  private var busy = false
  private var size = CGSize.zero
  private var cells = CGSize.zero

  func schedule() {
    pending = true
    deadline = Date().addingTimeInterval(0.18)
  }

  func update(_ panel: Panel, grid: Rex.Grid?) {
    guard panel.visible, panel.loaded > 0, panel.navigation == nil, let grid,
          grid.columns > 0, grid.rows > 0 else { return }
    let bounds = panel.web.bounds.size
    let target = CGSize(width: grid.columns, height: grid.rows)
    if size != bounds || cells != target {
      size = bounds
      cells = target
      schedule()
    }
    guard pending, !busy, Date() >= deadline else { return }
    pending = false
    busy = true
    let load = panel.loaded
    let config = WKSnapshotConfiguration()
    config.snapshotWidth = NSNumber(value: min(bounds.width, 2048 / panel.window.backingScaleFactor))
    panel.web.takeSnapshot(with: config) { [weak self] image, _ in
      guard let self else { return }
      guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        self.busy = false
        log("WebKit could not capture the terminal snapshot")
        return
      }
      DispatchQueue.global(qos: .utility).async {
        defer { DispatchQueue.main.async { self.busy = false } }
        guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        do {
          try Self.draw(png, columns: Int(target.width), rows: Int(target.height))
          DispatchQueue.main.async { self.renderedLoad = load }
        } catch {
          log("Could not write terminal snapshot: \(error)")
        }
      }
    }
  }

  private static func draw(_ png: Data, columns: Int, rows: Int) throws {
    // Kitty graphics packets carry at most 4096 base64 characters each.
    let payload = png.base64EncodedData()
    var frame = Data("\u{1b}[?25l\u{1b}[H".utf8)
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
