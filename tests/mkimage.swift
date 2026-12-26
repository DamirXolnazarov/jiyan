import AppKit
let img = NSImage(size: NSSize(width: 1400, height: 400)); img.lockFocus()
NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1400, height: 400).fill()
(CommandLine.arguments[2]).draw(in: NSRect(x: 30, y: 60, width: 1340, height: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
img.unlockFocus()
try! NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
