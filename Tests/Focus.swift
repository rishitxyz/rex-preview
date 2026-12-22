// Run from a visible Rex tab with a preview open. Pass the preview PID,
// preview block ID and neighboring terminal block ID, in that order.
import AppKit

guard CommandLine.arguments.count == 4, let pid = Int32(CommandLine.arguments[1]),
      let rex = NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").first
else { fatalError("Expected a running Rex app and PID PREVIEW_BLOCK TERMINAL_BLOCK") }

func focus(_ block: String) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["rex", "block", "focus", block]
  try process.run()
  process.waitUntilExit()
  precondition(process.terminationStatus == 0)
}

// Check the compositor directly. Polling rex-preview status misses a one-frame inversion.
func sample(_ duration: Double) {
  let end = ProcessInfo.processInfo.systemUptime + duration
  repeat {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
      as! [[String: Any]]
    func index(_ owner: Int32) -> Int? {
      windows.firstIndex { window in
        guard window[kCGWindowOwnerPID as String] as? Int32 == owner,
              let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let width = bounds["Width"] as? Double else { return false }
        return width > 200
      }
    }
    guard let web = index(pid), let host = index(rex.processIdentifier), web < host else {
      print("Preview disappeared or fell behind Rex during focus change")
      exit(1)
    }
    usleep(2000)
  } while ProcessInfo.processInfo.systemUptime < end
}

for delay in [0.45, 0.25, 0.15, 0.2, 0.35, 0.45] {
  try focus(CommandLine.arguments[2])
  sample(delay)
  try focus(CommandLine.arguments[3])
  rex.activate(options: [.activateAllWindows])
  sample(delay)
}
print("Preview stayed above Rex during six focus round trips")
