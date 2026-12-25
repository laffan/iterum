//
//  PreviewMatch.swift
//  Iterum
//
//  Develops a negative as bright as the viewfinder showed it.
//
//  The viewfinder is Apple's finished video: exposed, and drawn through their
//  tone curve. A negative developed with that curve off starts somewhere else,
//  and in a dim room a long way off — measured on real frames, about a stop
//  brighter in the lightest parts and up to four in the darkest, which turns
//  the shadows to grey and brings the noise up with them.
//
//  How far off isn't a number that can be written down here. It moves with the
//  light and with the phone, and Core Image says only that its own starting
//  point "varies with camera settings". So it is measured, frame by frame: the
//  viewfinder's brightnesses are kept at the press, the negative's are read off
//  a small development of it, and what is kept with the photograph is the move
//  from one to the other.
//
//  Two numbers make the move: an exposure, and how much of a tone curve goes on
//  after it. The curve's shape is fixed, and is the one Apple's own previews
//  have over their sensor data. Copying the viewfinder's brightnesses level by
//  level would follow it closer, and would also bend the picture wherever the
//  two frames weren't quite of the same thing.
//
//  Brightnesses are compared as a whole — the darkest twentieth with the
//  darkest twentieth, and so on up — not place by place. The two frames are a
//  moment apart and a hand moves in it.
//

import Foundation

// MARK: - A frame's brightnesses

/// How bright a frame is, from its darkest parts to its lightest: the linear
/// luminance reached at each of `count` even steps through its area.
struct ToneLevels: Equatable {

    static let count = 49

    let values: [Float]

    /// Nil for a frame with nothing in it to compare: a covered lens, or a
    /// render the app was pushed into the background under.
    init?(luminance: [Float]) {
        let sorted = luminance.filter(\.isFinite).map { max($0, 0) }.sorted()
        guard sorted.count >= 100 else { return nil }
        let values = (1...Self.count).map { step in
            sorted[min(sorted.count - 1, sorted.count * step / (Self.count + 1))]
        }
        self.init(values: values)
    }

    init?(values: [Float]) {
        guard values.count == Self.count, values.allSatisfy(\.isFinite),
              let brightest = values.last, brightest > 0.0005 else { return nil }
        self.values = values
    }
}

// MARK: - The move

/// What a negative is given on the way out of the RAW pipeline so that it
/// comes out as bright as the viewfinder was. Kept with the shot, so the frame
/// is developed the same way every time.
struct PreviewMatch: Codable, Equatable {

    /// Stops, given to the RAW pipeline itself, before it clips: highlights
    /// the brighter starting point had pushed past white come back with it.
    var exposure: Float
    /// How much of the tone curve goes on after, where 0 is none of it and 1 is
    /// what Apple's own previews have.
    var curve: Float
    /// The same move for Camera Raw, which starts from the sensor's numbers
    /// rather than from Core Image's and has a tone curve of its own. In stops,
    /// and nil when the sensor data couldn't be read.
    var cameraRawExposure: Float?

    static let exposureRange: ClosedRange<Float> = -6...4
    static let curveRange: ClosedRange<Float> = 0...1.8

    /// Linear light in, linear light out, 0...1 both ways.
    ///
    /// The strength bends the curve rather than mixing it with a straight
    /// line, so it only ever climbs.
    static func toned(_ light: Float, curve: Float) -> Float {
        guard curve > 0 else { return light }
        return bent(light, power: 1 + 0.5 * curve, knee: 0.03 / (curve * curve * curve))
    }

    /// A power curve that turns over into white: contrast in the shadows, and a
    /// shoulder above `knee`.
    private static func bent(_ light: Float, power: Float, knee: Float) -> Float {
        let raised = pow(min(max(light, 0), 1), power)
        return raised * (1 + knee) / (raised + knee)
    }

    // MARK: Finding it

    /// The exposure and curve that take `raw` nearest to `preview`.
    ///
    /// Nearest as it would be seen, so differences are weighed after the
    /// display's own encoding, and by their size rather than its square: a
    /// window the viewfinder held back on its own shouldn't darken the room it
    /// is in.
    static func fitting(_ raw: ToneLevels, to preview: ToneLevels) -> PreviewMatch {
        let pairs = comparable(raw, preview)
        func distance(_ exposure: Float, _ curve: Float) -> Float {
            // A frame of one flat brightness can be matched by any curve given
            // the right exposure, so a small pull says which.
            Self.distance(pairs, exposure: exposure) { toned($0, curve: curve) }
                + 0.004 * abs(curve - 1)
        }

        var best = (exposure: Float(0), curve: Float(1))
        var least = Float.infinity
        func search(_ exposures: StrideThrough<Float>, _ curves: StrideThrough<Float>) {
            for exposure in exposures where exposureRange.contains(exposure) {
                for curve in curves where curveRange.contains(curve) {
                    let found = distance(exposure, curve)
                    if found < least {
                        least = found
                        best = (exposure, curve)
                    }
                }
            }
        }

        // The whole range first, then closer in around what that found. A bit
        // more of one can pass for a bit less of the other, so the second look
        // reaches several of the first one's steps each way.
        search(stride(from: exposureRange.lowerBound, through: exposureRange.upperBound, by: 0.25),
               stride(from: curveRange.lowerBound, through: curveRange.upperBound, by: 0.1))
        let rough = best
        search(stride(from: rough.exposure - 0.75, through: rough.exposure + 0.75, by: 0.0625),
               stride(from: rough.curve - 0.3, through: rough.curve + 0.3, by: 0.025))
        return PreviewMatch(exposure: best.exposure, curve: best.curve, cameraRawExposure: nil)
    }

    /// The Exposure that brings `sensor`, drawn through Camera Raw's default
    /// curve, nearest to `preview`. The curve here is close to Adobe's rather
    /// than theirs, within a level or so of 255.
    static func cameraRawExposure(from sensor: ToneLevels, to preview: ToneLevels) -> Float {
        let pairs = comparable(sensor, preview)
        var best: Float = 0
        var least = Float.infinity
        // As far as the slider goes, and in its own steps.
        for hundredths in stride(from: -500, through: 500, by: 5) {
            let exposure = Float(hundredths) / 100
            let found = distance(pairs, exposure: exposure) { bent($0, power: 1.5, knee: 0.15) }
            if found < least {
                least = found
                best = exposure
            }
        }
        return best
    }

    /// The steps of the two that can be held against each other. A place that
    /// has already clipped says only that it was at least this bright, so it is
    /// left out — unless that leaves next to nothing.
    private static func comparable(_ raw: ToneLevels,
                                   _ preview: ToneLevels) -> [(raw: Float, seen: Float)] {
        let all = zip(raw.values, preview.values).map { (raw: $0, seen: encoded($1)) }
        let unclipped = all.filter { $0.raw < 0.99 }
        return unclipped.count >= 8 ? unclipped : all
    }

    private static func distance(_ pairs: [(raw: Float, seen: Float)],
                                 exposure: Float,
                                 tone: (Float) -> Float) -> Float {
        let gain = pow(2, exposure)
        let total = pairs.reduce(Float(0)) { sum, pair in
            sum + abs(encoded(tone(min(pair.raw * gain, 1))) - pair.seen)
        }
        return total / Float(max(1, pairs.count))
    }

    // MARK: sRGB

    static func encoded(_ light: Float) -> Float {
        let light = min(max(light, 0), 1)
        return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
    }

    static func decoded(_ level: Float) -> Float {
        level <= 0.04045 ? level / 12.92 : pow((level + 0.055) / 1.055, 2.4)
    }
}

// MARK: - The sensor's own numbers

extension ToneLevels {

    /// The brightnesses in a DNG's sensor data as Camera Raw reads them: over
    /// the black level, white balanced, evened out toward the corners, and
    /// raised by the file's own baseline exposure, before any curve.
    ///
    /// Averaged over blocks of photosites, which keeps the noise in the
    /// shadows from counting as tones of its own. Half the tiles are enough to
    /// say how bright a frame is, and take half the time.
    init?(sensor dng: Data, aspect: FrameAspect) {
        guard let raw = try? DNGRaw(dng),
              let filter = raw.bayerPattern,
              let neutral = raw.asShotNeutral,
              let shown = try? DNGCrop.defaultCrop(of: dng) else { return nil }

        let frame = DNGCrop.centred(aspect, in: shown)
        let left = raw.blackOriginColumn + frame.x
        let top = raw.blackOriginRow + frame.y
        let black = raw.blackLevels.reduce(0, +) / Float(max(1, raw.blackLevels.count))
        let range = raw.whiteLevel - black
        guard range > 0 else { return nil }

        let weights: [Float] = [0.2126, 0.7152, 0.0722]
        let gain = pow(2, raw.baselineExposure) / range
        let scale = (0..<3).map { weights[$0] * gain / Float(neutral[$0]) }
        let vignetting = raw.vignetting
        let block = 24

        var luminance: [Float] = []
        for index in 0..<raw.segmentCount {
            let segment = raw.segmentRect(index)
            let isSkipped = raw.segmentCount >= 16
                && (segment.x / max(1, segment.width) + segment.y / max(1, segment.height)) % 2 == 1
            guard !isSkipped else { continue }

            let columns = max(segment.x, left)..<max(segment.x, left, min(segment.x + segment.width, left + frame.width))
            let rows = max(segment.y, top)..<max(segment.y, top, min(segment.y + segment.height, top + frame.height))
            guard columns.count >= block, rows.count >= block else { continue }
            guard let samples = try? raw.segmentSamples(index) else { return nil }

            samples.withUnsafeBufferPointer { samples in
                for blockY in stride(from: rows.lowerBound, through: rows.upperBound - block, by: block) {
                    for blockX in stride(from: columns.lowerBound, through: columns.upperBound - block, by: block) {
                        var sums: (Float, Float, Float) = (0, 0, 0)
                        for y in blockY..<blockY + block {
                            let line = (y - segment.y) * segment.width - segment.x
                            let row = ((y - raw.blackOriginRow) & 1) * 2
                            for x in blockX..<blockX + block {
                                let light = Float(samples[line + x])
                                switch filter[row + ((x - raw.blackOriginColumn) & 1)] {
                                case 0:  sums.0 += light
                                case 1:  sums.1 += light
                                default: sums.2 += light
                                }
                            }
                        }
                        // A quarter of a block is red, a quarter blue and half
                        // of it green.
                        let quarter = Float(block * block / 4)
                        let light = (sums.0 / quarter - black) * scale[0]
                            + (sums.1 / (quarter * 2) - black) * scale[1]
                            + (sums.2 / quarter - black) * scale[2]
                        luminance.append(light * (vignetting?.gain(x: Double(blockX + block / 2),
                                                                   y: Double(blockY + block / 2)) ?? 1))
                    }
                }
            }
        }
        self.init(luminance: luminance)
    }
}
