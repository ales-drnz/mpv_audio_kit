// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The hand and the eye of scripts/ci/carplay.sh:
//
//   touch <x> <y>   clicks a point of the Mac's screen
//   read <png>      prints the colour the cover gives the picture of the car
//                   (red, green, blue or none) and every text in it, on one line

import AppKit
import Vision

func click(_ x: Double, _ y: Double) {
  let at = CGPoint(x: x, y: y)
  // Simulator takes a click with no pause between the two for nothing.
  for (type, pause) in [(CGEventType.mouseMoved, 40_000), (.leftMouseDown, 150_000), (.leftMouseUp, 0)] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?
      .post(tap: .cghidEventTap)
    usleep(useconds_t(pause))
  }
}

func read(_ path: String) throws -> String {
  guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
  else { return "" }
  let request = VNRecognizeTextRequest()
  request.usesLanguageCorrection = false
  try VNImageRequestHandler(cgImage: image).perform([request])
  let texts = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
  // The cover, blurred, is the background: its colour is whole at the right
  // edge, half way down.
  let edge = NSBitmapImageRep(cgImage: image)
    .colorAt(x: image.width - 10, y: image.height / 2)?.usingColorSpace(.sRGB)
  let parts = [
    ("red", edge?.redComponent ?? 0), ("green", edge?.greenComponent ?? 0), ("blue", edge?.blueComponent ?? 0),
  ].sorted { $0.1 > $1.1 }
  let colour = parts[0].1 - parts[1].1 < 0.1 ? "none" : parts[0].0
  return ([colour] + texts).joined(separator: " | ")
}

let arguments = CommandLine.arguments
switch arguments.dropFirst().first {
case "touch": click(Double(arguments[2])!, Double(arguments[3])!)
case "read": print(try read(arguments[2]))
default: exit(2)
}
