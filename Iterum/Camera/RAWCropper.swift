//
//  RAWCropper.swift
//  Iterum
//
//  The crop in the form Camera Raw wants it, for a negative that couldn't be
//  cropped itself.
//
//  `DNGCrop` writes the frame's shape into the DNG, which holds in every
//  converter. A file it can't make room in still has a sidecar, and
//  `cropFractions` gives the same rectangle as the fractions a sidecar takes.
//  Only ever one of the two, or the frame would be cropped twice.
//
//  `embedding(_:into:)` does the other half: Adobe stores develop settings
//  *inside* a DNG rather than in a sidecar beside it, so getting the look into
//  the file is what makes it travel reliably.
//

import Foundation
import ImageIO

enum RAWCropper {

    /// The largest centred frame of a shape, as fractions of the oriented
    /// picture — what `crs:CropTop`/`Left`/`Bottom`/`Right` take.
    struct CropFractions: Equatable {
        var top: Double
        var left: Double
        var bottom: Double
        var right: Double

        /// All of what the file shows, for one that is cropped already.
        static let whole = CropFractions(top: 0, left: 0, bottom: 1, right: 1)
    }

    // MARK: - Embedding settings

    /// Writes Camera Raw settings into the DNG itself.
    ///
    /// A sidecar is the documented mechanism for proprietary raw formats, but
    /// for DNG Adobe reads and writes metadata inside the file — so a `.xmp`
    /// sitting beside a `.dng` is easily ignored. Returns nil when the
    /// container can't be rewritten, in which case the sidecar is all there is.
    static func embedding(_ xmp: String, into dngData: Data) -> Data? {
        guard let xmpData = xmp.data(using: .utf8),
              let metadata = CGImageMetadataCreateFromXMPData(xmpData as CFData),
              let source = CGImageSourceCreateWithData(dngData as CFData, nil),
              let type = CGImageSourceGetType(source) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else {
            return nil
        }

        // CopyImageSource is the metadata-only path: it rewrites the container
        // without touching the image data.
        var error: Unmanaged<CFError>?
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: metadata,
            kCGImageDestinationMergeMetadata: true,
        ]
        let copied = CGImageDestinationCopyImageSource(destination,
                                                       source,
                                                       options as CFDictionary,
                                                       &error)
        error?.release()

        guard copied, output.length > 0 else { return nil }
        return output as Data
    }

    // MARK: - Geometry

    /// The frame, expressed the way Camera Raw stores a crop: fractions of the
    /// picture *as displayed*, so orientation has to be applied first.
    static func cropFractions(_ dngData: Data, aspect: FrameAspect) -> CropFractions? {
        guard let source = CGImageSourceCreateWithData(dngData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let size = shownSize(in: properties) else {
            return nil
        }

        // Orientations 5–8 are the quarter turns, which swap the axes.
        let orientation = (properties[kCGImagePropertyOrientation as String] as? Int) ?? 1
        let isQuarterTurn = (5...8).contains(orientation)
        let shown = isQuarterTurn ? CGSize(width: size.height, height: size.width) : size
        let frame = aspect.fitted(in: shown)

        let insetX = Double((shown.width - frame.width) / 2 / shown.width)
        let insetY = Double((shown.height - frame.height) / 2 / shown.height)

        return CropFractions(top: insetY, left: insetX, bottom: 1 - insetY, right: 1 - insetX)
    }

    /// The size of what the file shows as it stands: its default crop, or the
    /// whole image where it doesn't have one.
    private static func shownSize(in properties: [String: Any]) -> CGSize? {
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        let size = numbers(dng?[kCGImagePropertyDNGDefaultCropSize as String])

        if size.count == 2, size[0] > 0, size[1] > 0 {
            return CGSize(width: size[0], height: size[1])
        }
        if let pixelWidth = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
           let pixelHeight = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
           pixelWidth > 0, pixelHeight > 0 {
            return CGSize(width: pixelWidth, height: pixelHeight)
        }
        return nil
    }

    /// The tags come back as CFNumbers; bridge them without assuming a type.
    private static func numbers(_ value: Any?) -> [Double] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { ($0 as? NSNumber)?.doubleValue }
    }
}
