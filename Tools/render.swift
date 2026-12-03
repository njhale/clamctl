// render draws an SVG into a square PNG of the given pixel size, for `make icons`.
// It uses NSImage's built-in SVG support, so building the icons needs nothing beyond macOS.
// That support is undocumented and reported to work on macOS 14 and later.
import AppKit

let args = CommandLine.arguments
guard args.count == 4, let pixels = Int(args[2]) else {
    FileHandle.standardError.write(Data("usage: render <svg> <pixels> <png>\n".utf8))
    exit(1)
}
// NSImage returns nil for a missing file and for an SVG it can't read.
guard let image = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write(Data("render: can't load \(args[1])\n".utf8))
    exit(1)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
