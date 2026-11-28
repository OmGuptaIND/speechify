import AppKit

// Draws the app icon: three lines of text on paper, the middle one a sound wave.
let output = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
NSGraphicsContext.current?.imageInterpolation = .high
let bounds = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: bounds, xRadius: 185, yRadius: 185)
let paper = NSGradient(
  starting: NSColor(srgbRed: 0.984, green: 0.973, blue: 0.945, alpha: 1),
  ending: NSColor(srgbRed: 0.941, green: 0.918, blue: 0.863, alpha: 1))!
paper.draw(in: tile, angle: -80)
NSColor(srgbRed: 0.886, green: 0.851, blue: 0.776, alpha: 1).setStroke()
tile.lineWidth = 4
tile.stroke()

// The mark on a 64-unit grid, scaled to 560 points and centred.
let unit: CGFloat = 560 / 64
let origin = NSPoint(x: 512 - 280, y: 512 + 280)  // top-left of the grid, y flipped below
func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: origin.x + x * unit, y: origin.y - y * unit) }
func stroke(_ points: [(CGFloat, CGFloat)], color: NSColor) {
  let path = NSBezierPath()
  path.lineWidth = 6 * unit
  path.lineCapStyle = .round
  path.lineJoinStyle = .round
  path.move(to: point(points[0].0, points[0].1))
  for p in points.dropFirst() { path.line(to: point(p.0, p.1)) }
  color.setStroke()
  path.stroke()
}
let ink = NSColor(srgbRed: 0.169, green: 0.149, blue: 0.125, alpha: 1)
let blue = NSColor(srgbRed: 0.278, green: 0.349, blue: 0.969, alpha: 1)
stroke([(12, 18), (52, 18)], color: ink)
stroke([(12, 32), (18, 32), (21, 25), (25, 39), (29, 25), (33, 39), (36, 32), (52, 32)], color: blue)
stroke([(12, 46), (38, 46)], color: ink)
image.unlockFocus()
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
