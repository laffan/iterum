//
//  RAWDeveloper.swift
//  Iterum
//
//  Develops a Bayer RAW capture ourselves instead of letting Apple hand us a
//  finished JPEG.
//
//  A DNG holds undemosaiced sensor data, so there is no way to write a grade
//  *into* one — the look would have to survive being re-mosaiced, which throws
//  away most of what it did. What is possible, and what this does, is move the
//  grade to the other end: demosaic the sensor data ourselves with every piece
//  of Apple's cosmetic processing switched off, and apply the look to that
//  rather than to their finished output.
//
//  What gets bypassed, unconditionally:
//    · luminance and colour noise reduction
//    · sharpening and detail enhancement
//    · local tone mapping
//    · contrast and moiré reduction
//    · gamut mapping
//
//  What stays negotiable is the global tone curve, which is a rendering
//  intent rather than processing — see `PositiveFilmProfile.rawBoost`.
//
//  And what goes on after it is the frame's own: the move that makes it as
//  bright as the viewfinder was when it was taken — see `PreviewMatch`.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum RAWDeveloper {

    enum DevelopError: LocalizedError {
        case notRAW
        case undecodable

        var errorDescription: String? {
            switch self {
            case .notRAW:      return "That capture had no RAW data."
            case .undecodable: return "The RAW file could not be developed."
            }
        }
    }

    /// Demosaics `dngData` with Apple's processing disabled and returns the
    /// image in the context's working space, upright.
    ///
    /// `match` is what the shot was given to look like its viewfinder. Nil for
    /// a frame that has none, which is developed where Core Image starts it.
    static func develop(dngData: Data,
                        profile: PositiveFilmProfile,
                        match: PreviewMatch?,
                        orientation: CGImagePropertyOrientation?,
                        scale: Float = 1) throws -> CIImage {
        guard let filter = CIRAWFilter(imageData: dngData, identifierHint: nil) else {
            throw DevelopError.undecodable
        }

        // Everything Apple would otherwise do to make a JPEG look good.
        //
        // The two amounts below are the whole noise-reduction surface the
        // CIRAWFilter class exposes. The finer-grained noiseReduction* knobs
        // belong to the older CIFilter(imageData:options:) key-based API and
        // have no equivalent here.
        filter.luminanceNoiseReductionAmount = 0
        filter.colorNoiseReductionAmount = 0
        filter.sharpnessAmount = 0
        filter.detailAmount = 0
        filter.contrastAmount = 0
        filter.moireReductionAmount = 0
        filter.localToneMapAmount = 0
        filter.isGamutMappingEnabled = false

        // The global tone curve. At 0 the response is linear to the scene,
        // which is the fullest bypass available through this API.
        filter.boostAmount = profile.rawBoostAmount
        filter.boostShadowAmount = 0

        // Here rather than on the finished image, so that it comes off before
        // the pipeline clips.
        if let match {
            filter.exposure = match.exposure
        }

        if let orientation {
            filter.orientation = orientation
        }

        // Demosaicing a 12MP frame to fill a phone-sized square is wasted work;
        // the RAW pipeline can produce the smaller image directly.
        if scale < 1 {
            filter.scaleFactor = scale
        }

        guard let image = filter.outputImage else { throw DevelopError.undecodable }
        return match.map { toned(image, by: $0) } ?? image
    }

    // MARK: - Matching the viewfinder

    /// The other half of a match: its tone curve.
    ///
    /// On each channel by itself, which is what gives colours in the shadows
    /// the weight they have in the viewfinder. Sampled evenly in display levels
    /// rather than in light, so the shadows get their share of the samples.
    private static func toned(_ image: CIImage, by match: PreviewMatch) -> CIImage {
        guard match.curve > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return image }

        let samples = 1024
        var values = [Float]()
        values.reserveCapacity(samples * 3)
        for index in 0..<samples {
            let light = PreviewMatch.decoded(Float(index) / Float(samples - 1))
            let level = PreviewMatch.encoded(PreviewMatch.toned(light, curve: match.curve))
            values.append(contentsOf: [level, level, level])
        }

        let curve = CIFilter.colorCurves()
        curve.inputImage = image
        curve.curvesData = values.withUnsafeBufferPointer { Data(buffer: $0) }
        curve.curvesDomain = CIVector(x: 0, y: 1)
        curve.colorSpace = sRGB
        return curve.outputImage ?? image
    }

    /// What `dngData` has to be given to come out as bright as `preview`.
    ///
    /// Found by developing it, small, the way it is going to be developed, so
    /// whatever Core Image does to this phone's files is in the measurement
    /// rather than assumed. Twice: once as it comes, and once at the exposure
    /// that found, by which time what had been clipped can be seen.
    ///
    /// Reaches for the GPU, like the development it is part of.
    static func match(_ dngData: Data,
                      to preview: ToneLevels,
                      profile: PositiveFilmProfile,
                      aspect: FrameAspect,
                      context: CIContext) -> PreviewMatch? {
        func levels(at exposure: Float) -> ToneLevels? {
            let trial = PreviewMatch(exposure: exposure, curve: 0, cameraRawExposure: nil)
            guard let developed = try? develop(dngData: dngData,
                                               profile: profile,
                                               match: trial,
                                               orientation: nil,
                                               scale: 0.125) else { return nil }
            return self.levels(of: developed.centerCropped(to: aspect), context: context)
        }

        guard let asItComes = levels(at: 0) else { return nil }
        let rough = PreviewMatch.fitting(asItComes, to: preview)
        guard let exposed = levels(at: rough.exposure) else { return nil }

        var match = PreviewMatch.fitting(exposed, to: preview)
        let range = PreviewMatch.exposureRange
        match.exposure = min(max(rough.exposure + match.exposure, range.lowerBound), range.upperBound)
        match.cameraRawExposure = ToneLevels(sensor: dngData, aspect: aspect).map {
            PreviewMatch.cameraRawExposure(from: $0, to: preview)
        }
        return match
    }

    /// How bright an image is, read off a small copy of it.
    static func levels(of image: CIImage, context: CIContext) -> ToneLevels? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite,
              let linear = CGColorSpace(name: CGColorSpace.linearSRGB) else { return nil }

        var small = image
        let scale = 128 / min(extent.width, extent.height)
        if scale < 1 {
            small = image.applyingFilter("CILanczosScaleTransform",
                                         parameters: [kCIInputScaleKey: scale,
                                                      kCIInputAspectRatioKey: 1])
        }

        let bounds = small.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        guard width > 0, height > 0 else { return nil }

        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(small,
                           toBitmap: base,
                           rowBytes: width * 4 * MemoryLayout<Float>.size,
                           bounds: bounds,
                           format: .RGBAf,
                           colorSpace: linear)
        }

        // The rim of a scaled image is part transparent, and reads as dark.
        let luminance = stride(from: 0, to: pixels.count, by: 4).compactMap { at -> Float? in
            guard pixels[at + 3] > 0.99 else { return nil }
            return pixels[at] * 0.2126 + pixels[at + 1] * 0.7152 + pixels[at + 2] * 0.0722
        }
        return ToneLevels(luminance: luminance)
    }

    /// A negative out of the store, in colour.
    ///
    /// One shot in black and white is a black-and-white DNG to everything that
    /// opens it, with the colour it was made from kept inside. The look needs
    /// that colour: how light a red or a blue comes out in grey is the colour
    /// mixer's to say, and it says it before the grey. So everything here that
    /// develops a stored negative reads it through this.
    ///
    /// Mapped rather than read, since what a black-and-white one is made of is
    /// mostly the part this leaves out.
    static func negative(at url: URL) throws -> Data {
        MonochromeNegative.colour(in: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// The negative developed and cropped to the same frame as the JPEG, with
    /// no look applied, at roughly the size asked for.
    ///
    /// `CIRAWFilter` can demosaic straight to a smaller image, so a viewer-sized
    /// preview never pays for a full-sensor development.
    static func developedImage(at url: URL,
                               profile: PositiveFilmProfile,
                               match: PreviewMatch?,
                               aspect: FrameAspect,
                               maxPixelSize: CGFloat) -> CIImage? {
        guard let data = try? negative(at: url) else { return nil }
        let properties = self.properties(of: data)

        var scale: Float = 1
        if let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
           width > 0 {
            scale = Float(min(1, maxPixelSize / width))
        }

        guard let developed = try? develop(dngData: data,
                                           profile: profile,
                                           match: match,
                                           orientation: orientation(from: properties),
                                           scale: scale) else {
            return nil
        }
        return developed.centerCropped(to: aspect)
    }

    /// The negative as it stands — what the hold-to-peek gesture shows.
    static func previewImage(at url: URL,
                             profile: PositiveFilmProfile,
                             match: PreviewMatch?,
                             aspect: FrameAspect,
                             maxPixelSize: CGFloat,
                             context: CIContext) -> UIImage? {
        guard var frame = developedImage(at: url, profile: profile, match: match, aspect: aspect,
                                         maxPixelSize: maxPixelSize) else {
            return nil
        }
        // Developed from its colour, but a monochrome frame's negative is a
        // monochrome one, and that is what this shows.
        if profile.blackAndWhite {
            frame = desaturated(frame)
        }
        guard let cgImage = context.createCGImage(frame, from: frame.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Fully desaturated, for previewing a negative behind a monochrome look.
    static func desaturated(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
    }

    /// The preview inside a DNG with the colour taken out, for a negative that
    /// has had its own taken out: the same size, and still three equal channels,
    /// which is what the directory describing it says it has.
    ///
    /// Drawn by Core Graphics rather than Core Image, because negatives are
    /// finished behind the shooting and the app may have left by then, when the
    /// GPU is out of reach.
    static func greyPreview(_ jpeg: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let colour = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let grey = redrawn(colour, in: CGColorSpaceCreateDeviceGray(), alpha: .none),
              let image = redrawn(grey, in: sRGB, alpha: .noneSkipLast) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length > 0 else { return nil }
        return output as Data
    }

    private static func redrawn(_ image: CGImage,
                                in space: CGColorSpace,
                                alpha: CGImageAlphaInfo) -> CGImage? {
        guard let context = CGContext(data: nil,
                                      width: image.width,
                                      height: image.height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: alpha.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The file's own metadata, which the derived JPEG carries forward.
    static func properties(of dngData: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(dngData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return [:]
        }
        return properties
    }

    /// Reads the orientation the sensor recorded, so the developed frame comes
    /// out upright the way the processed path does.
    static func orientation(from metadata: [String: Any]) -> CGImagePropertyOrientation? {
        guard let raw = metadata[kCGImagePropertyOrientation as String] as? UInt32 else {
            return nil
        }
        return CGImagePropertyOrientation(rawValue: raw)
    }
}
