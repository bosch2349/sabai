// Draws one caption as a PNG strip, because this Mac's ffmpeg has no text filter.
//   swift scripts/caption.swift "text" out.png [width]
import AppKit
let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: caption.swift text out.png [width]"); exit(1) }
let width = args.count > 3 ? Int(args[3]) ?? 1920 : 1920, height = 110
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSColor(red: 0.04, green: 0.36, blue: 0.29, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
let style = NSMutableParagraphStyle(); style.alignment = .center
let text = NSAttributedString(string: args[1], attributes: [.font: NSFont.systemFont(ofSize: 30, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: style])
let box = text.boundingRect(with: NSSize(width: width - 120, height: 1000), options: .usesLineFragmentOrigin)
guard box.height <= CGFloat(height) else { print("too long: \(args[1])"); exit(1) }
text.draw(with: NSRect(x: 60, y: (CGFloat(height) - box.height) / 2, width: CGFloat(width - 120), height: box.height), options: .usesLineFragmentOrigin)
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
