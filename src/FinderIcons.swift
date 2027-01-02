import AppKit

extension FinderIcon {
    private static let cache = NSCache<NSString, NSImage>()

    var image: NSImage? {
        let key = rawValue as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        // Finder Sync runs in its own sandbox. Both bundles carry the same artwork.
        let folder = self == .dog ? nil : "FinderIcons"
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "svg", subdirectory: folder),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        Self.cache.setObject(image, forKey: key)
        return image
    }

    // Finder can draw the transferred pixels without applying the template tint.
    // Capture the menu appearance because drawing may be deferred until archiving.
    func menuImage(for appearance: NSAppearance) -> NSImage? {
        tintedImage(appearance.name.rawValue) {
            appearance.performAsCurrentDrawingAppearance { NSColor.labelColor.setFill() }
        }
    }

    var highlightedImage: NSImage? {
        tintedImage("highlighted") { NSColor.white.setFill() }
    }

    private func tintedImage(_ tint: String, setFill: @escaping () -> Void) -> NSImage? {
        let key = "\(rawValue).\(tint)" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        guard let source = image else { return nil }
        let result = NSImage(size: source.size, flipped: false) { rect in
            source.draw(in: rect)
            setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        Self.cache.setObject(result, forKey: key)
        return result
    }
}
