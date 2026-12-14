import AppKit

@main
struct RenderAppIcon {
    enum RenderError: Error { case couldNotEncodeImage }

    static func main() throws {
        let iconSet = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let file = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
                try png(pixels: size * scale).write(to: iconSet.appendingPathComponent(file))
            }
        }
    }

    private static func png(pixels: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw RenderError.couldNotEncodeImage
        }
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw RenderError.couldNotEncodeImage }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let bounds = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        let padding = bounds.width * 0.09
        DeckMark.drawTile(in: bounds.insetBy(dx: padding, dy: padding))
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw RenderError.couldNotEncodeImage
        }
        return data
    }
}
