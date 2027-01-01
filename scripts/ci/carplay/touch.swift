// Clicks or drags at points of the screen: touch x y [x2 y2]
import CoreGraphics
import Foundation
let a = CommandLine.arguments.dropFirst().compactMap(Double.init)
print("may post events: \(CGPreflightPostEventAccess())")
func post(_ type: CGEventType, _ x: Double, _ y: Double) {
  CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
  usleep(40_000)
}
post(.mouseMoved, a[0], a[1])
post(.leftMouseDown, a[0], a[1])
if a.count == 4 {
  for i in 1...12 { let f = Double(i) / 12; post(.leftMouseDragged, a[0] + (a[2] - a[0]) * f, a[1] + (a[3] - a[1]) * f) }
  post(.leftMouseUp, a[2], a[3])
} else {
  usleep(150_000)
  post(.leftMouseUp, a[0], a[1])
}
print("pointer at \(CGEvent(source: nil)?.location ?? .zero)")
