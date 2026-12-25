//
//  DNGCrop.swift
//  Iterum
//
//  The frame's shape, written into the negative itself.
//
//  A DNG says which part of the sensor a converter should show: DefaultCropOrigin
//  and DefaultCropSize, a rectangle in raw pixels. Narrowing it crops the file in
//  every converter without moving a photosite — everything outside it is still
//  in there.
//
//  An iPhone's DNG doesn't carry either tag; the whole frame is what a reader
//  takes when they are missing. So there is nothing to overwrite, and room has
//  to be made: `TIFFFile.rewrite` lays a longer copy of the image's directory at
//  the end of the file and points at that instead. This used to be asked of
//  ImageIO, which only works where iOS is willing to author a DNG.
//

import Foundation

enum DNGCrop {

    enum Failure: LocalizedError {
        case noSensorImage

        var errorDescription: String? { "The negative has no sensor image to crop." }
    }

    /// A rectangle in raw pixels, from the corner of the sensor's active area.
    struct Rectangle: Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int
    }

    private static let originTag: UInt16 = 50719
    private static let sizeTag: UInt16 = 50720

    /// The same DNG showing only the largest centred frame of `aspect`.
    ///
    /// Taken from what the file already shows, so a negative cropped before is
    /// cropped within that — and one that is this shape already is handed back
    /// untouched.
    static func cropped(_ dng: Data, to aspect: FrameAspect) throws -> Data {
        var file = try TIFFFile(dng)
        let directory = try sensorImage(in: file)
        let shown = try defaultCrop(of: directory, in: file)
        let target = centred(aspect, in: shown)
        guard target != shown else { return dng }

        try file.rewrite(directory, setting: [
            (originTag, [target.x, target.y]),
            (sizeTag, [target.width, target.height]),
        ])
        return file.data
    }

    /// What a converter shows of the file as it stands.
    static func defaultCrop(of dng: Data) throws -> Rectangle {
        let file = try TIFFFile(dng)
        return try defaultCrop(of: sensorImage(in: file), in: file)
    }

    /// The largest centred frame of `aspect` inside `shown`.
    ///
    /// The *offset* is rounded to even rather than the coordinate: evening the
    /// coordinate can land before the rectangle's own corner when that corner
    /// is odd. An even offset also leaves the same colour of the filter array
    /// at the corner, which is the phase that matters.
    static func centred(_ aspect: FrameAspect, in shown: Rectangle) -> Rectangle {
        let size = aspect.fitted(in: CGSize(width: shown.width, height: shown.height))
        // An edge that isn't being cut is left exactly as it was.
        let width = Int(size.width) >= shown.width ? shown.width : even(Double(size.width))
        let height = Int(size.height) >= shown.height ? shown.height : even(Double(size.height))
        return Rectangle(x: shown.x + even(Double(shown.width - width) / 2),
                         y: shown.y + even(Double(shown.height - height) / 2),
                         width: width,
                         height: height)
    }

    /// The full-size sensor image: not a preview, and either a colour filter
    /// array or linear raw.
    private static func sensorImage(in file: TIFFFile) throws -> TIFFFile.Directory {
        func first(_ tag: UInt16, in directory: TIFFFile.Directory) -> Int? {
            directory[tag].map { file.integer($0, at: 0) }
        }
        guard let image = try file.directories().first(where: {
            (first(254, in: $0) ?? 0) == 0 && [32803, 34892].contains(first(262, in: $0) ?? 0)
        }) else {
            throw Failure.noSensorImage
        }
        return image
    }

    private static func defaultCrop(of image: TIFFFile.Directory, in file: TIFFFile) throws -> Rectangle {
        var width = image[256].map { file.integer($0, at: 0) } ?? 0
        var height = image[257].map { file.integer($0, at: 0) } ?? 0
        if let area = image[50829].map({ file.integers($0) }), area.count >= 4 {
            width = area[3] - area[1]
            height = area[2] - area[0]
        }

        var shown = Rectangle(x: 0, y: 0, width: width, height: height)
        if let origin = image[originTag].map({ file.numbers($0) }), origin.count >= 2,
           let size = image[sizeTag].map({ file.numbers($0) }), size.count >= 2 {
            shown = Rectangle(x: Int(origin[0]), y: Int(origin[1]),
                              width: Int(size[0]), height: Int(size[1]))
        }
        guard shown.width > 1, shown.height > 1, shown.x >= 0, shown.y >= 0 else {
            throw Failure.noSensorImage
        }
        return shown
    }

    /// Largest even integer no greater than `value`.
    private static func even(_ value: Double) -> Int {
        Int((value / 2).rounded(.down)) * 2
    }
}
