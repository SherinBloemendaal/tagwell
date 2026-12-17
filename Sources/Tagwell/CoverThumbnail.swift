import CoreGraphics
import Foundation
import ID3Kit
import ImageIO

/// The small cover picture a row in the file list shows. Cover art in a tag is often a full-size
/// photo, so it is scaled down off the main actor, once per picture, and kept with its file.
nonisolated enum CoverThumbnail {
    /// The side of the tile in the file list, in points.
    static let side: CGFloat = 34

    /// The picture in `data`, at most `maxPixelSize` pixels on its long side. Nil when `data` is not
    /// a picture the system can read.
    @concurrent
    static func make(from data: Data, maxPixelSize: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension EditableFile {
    /// The thumbnail of the cover art the file has now, when it was made already.
    var coverThumbnail: CGImage? {
        guard let made = madeThumbnail, made.artwork == fields.artwork else { return nil }
        return made.image
    }

    /// Makes the thumbnail of the current cover art, unless it is there already. `scale` is the
    /// display's pixels per point.
    func makeCoverThumbnail(scale: CGFloat) async {
        guard let artwork = fields.artwork, coverThumbnail == nil else { return }
        let pixels = Int((CoverThumbnail.side * max(scale, 1)).rounded(.up))
        guard let image = await CoverThumbnail.make(from: artwork.data, maxPixelSize: pixels) else { return }
        // The cover art may have changed while the picture was scaled; that one gets its own run.
        guard fields.artwork == artwork else { return }
        madeThumbnail = (artwork, image)
    }
}
