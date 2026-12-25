//
//  MonochromeNegative.swift
//  Iterum
//
//  A colour negative turned into a black-and-white one that is still a negative.
//
//  A sensor under a colour filter can't take a monochrome photograph: each
//  photosite measured one colour, and how bright the scene was there has to be
//  worked out from its neighbours. What can be done is to work it out here,
//  from the sensor's own numbers, and put the answer back where they were — the
//  way a double exposure's sum is put back.
//
//  The container is still a Bayer DNG, because that is what every converter
//  knows how to open. A file marked as having no filter at all exists, and a
//  Leica writes one, but whether iOS and everything downstream of it will
//  develop one is not something to stake a photograph on. So each photosite is
//  given what it would have read had the subject been grey and exactly that
//  bright: the brightness, times what white comes to through that photosite's
//  filter in the light of the frame, on top of the black level. A converter
//  undoes the filter and the white balance as it always does, finds red, green
//  and blue equal everywhere, and has a black-and-white photograph with all of
//  the sensor's range still in it.
//
//  The two things that follow from that:
//    · the grey is neutral at the white balance the frame was shot at, and a
//      converter whose white balance is moved will tint it, as it would a print
//    · there is no colour left for a converter to mix. That was decided here,
//      by the weights below
//
//  Colour isn't thrown away, though. The sensor image that was replaced stays
//  in the file where Apple put it, referenced by nothing, and the few hundred
//  bytes that were changed to say so are kept at the very end, past anything a
//  reader of TIFF goes looking for. `colour(in:)` puts them back, and what it
//  returns is the negative as it was before, to the byte. That is what the
//  develop screen works from, so the colour mixer still decides how light a
//  blue sky comes out in black and white. Another app that rewrites the file
//  may drop that part, and then it is a black-and-white negative and no more.
//

import Foundation

enum MonochromeNegative {

    enum Failure: LocalizedError {
        case unknownFilter
        case noWhiteBalance

        var errorDescription: String? {
            switch self {
            case .unknownFilter:  return "The negative's colour filter isn't one Iterum knows."
            case .noWhiteBalance: return "The negative doesn't say what white was."
            }
        }
    }

    /// How much of each colour goes into the grey: the same Rec. 709 weights
    /// the look turns a frame grey with, here on the light itself.
    ///
    /// The matrices in an iPhone's DNG put the exact answer for each sensor
    /// close by — green between seven and nine tenths, red most of the rest,
    /// blue about nothing — and differ from one phone and one light to the
    /// next by more than they differ from this.
    static let weights: (red: Float, green: Float, blue: Float) = (0.2126, 0.7152, 0.0722)

    // MARK: - To black and white

    /// The same negative in black and white, with the colour one kept inside.
    ///
    /// `greyPreview` is given each JPEG preview in the file and returns it
    /// without its colour, at the same size. Nil leaves that preview alone.
    static func written(from dng: Data, greyPreview: (Data) -> Data? = { _ in nil }) throws -> Data {
        let raw = try DNGRaw(dng)
        let mixer = try Mixer(raw)
        let grey = mixer.grey(from: try raw.decodedImage())

        let replaced = try raw.replacingImage(with: grey,
                                              exposureTime: nil,
                                              noise: mixer.noise,
                                              keepingOriginal: true)
        let finished = (try? replacingPreviews(in: replaced, with: greyPreview)) ?? replaced
        return Undo.appended(to: finished, original: dng)
    }

    /// Whether a negative was made by `written(from:)`.
    static func isMonochrome(_ dng: Data) -> Bool { Undo(in: dng) != nil }

    /// The colour negative a black-and-white one was made from, byte for byte.
    /// Anything else comes back as it is.
    static func colour(in dng: Data) -> Data {
        Undo(in: dng)?.restored(from: dng) ?? dng
    }

    // MARK: - Working out the brightness

    /// One set of numbers for each of the four places in the filter's
    /// two-by-two: how much of a photosite and of each neighbour goes into the
    /// brightness there.
    ///
    /// The missing two colours are estimated the way Malvar, He and Cutler do
    /// it — from the neighbours of that colour, corrected by how the photosite's
    /// own colour is changing — which is a fixed five-by-five filter. So is the
    /// weighted sum of the three, and that is all that is worked out here:
    /// brightness straight from the mosaic, one pass, nothing decided about
    /// colour on the way.
    private struct Mixer {

        struct Kernel {
            var centre: Float = 0
            var beside: Float = 0
            var above: Float = 0
            var diagonal: Float = 0
            var farBeside: Float = 0
            var farAbove: Float = 0
        }

        let width: Int
        let height: Int
        /// By place in the two-by-two, from the image's corner.
        let kernels: [Kernel]
        /// What takes the light at each place to a number where white is 1.
        let gains: [Float]
        /// And back.
        let levels: [Float]
        let black: BayerStack.BlackPattern
        let white: Float
        let noise: (signal: Double, floor: Double)

        init(_ raw: DNGRaw) throws {
            guard let filter = raw.bayerPattern else { throw Failure.unknownFilter }
            guard let neutral = raw.asShotNeutral else { throw Failure.noWhiteBalance }
            let black = raw.blackLevels.reduce(0, +) / Float(max(1, raw.blackLevels.count))
            let range = raw.whiteLevel - black
            guard range > 0 else { throw Failure.noWhiteBalance }

            width = raw.width
            height = raw.height
            white = raw.whiteLevel
            self.black = BayerStack.BlackPattern(width: raw.width, raw: raw)

            // The pattern is anchored at the active area's corner, which can be
            // an odd number of photosites in.
            func colour(_ row: Int, _ column: Int) -> Int {
                let y = ((row - raw.blackOriginRow) % 2 + 2) % 2
                let x = ((column - raw.blackOriginColumn) % 2 + 2) % 2
                return filter[y * 2 + x]
            }

            let weight = [MonochromeNegative.weights.red,
                          MonochromeNegative.weights.green,
                          MonochromeNegative.weights.blue]
            var kernels: [Kernel] = []
            var colours: [Int] = []
            var signal = 0.0
            var floor = 0.0

            for row in 0..<2 {
                for column in 0..<2 {
                    let own = colour(row, column)
                    // The colour to either side, and the one above and below:
                    // the same at a red or a blue, one of each at a green.
                    let beside = colour(row, column + 1)
                    let above = colour(row + 1, column)
                    let diagonal = colour(row + 1, column + 1)

                    var kernel = Kernel()
                    if own == 1 {
                        let along = weight[beside]
                        let across = weight[above]
                        kernel.centre = weight[1] + (along + across) * 5 / 8
                        kernel.beside = along * 4 / 8
                        kernel.above = across * 4 / 8
                        kernel.diagonal = -(along + across) / 8
                        kernel.farBeside = (-along + across / 2) / 8
                        kernel.farAbove = (along / 2 - across) / 8
                    } else {
                        let opposite = weight[diagonal]
                        kernel.centre = weight[own] + weight[1] * 4 / 8 + opposite * 6 / 8
                        kernel.beside = weight[1] * 2 / 8
                        kernel.above = weight[1] * 2 / 8
                        kernel.diagonal = opposite * 2 / 8
                        kernel.farBeside = -(weight[1] + opposite * 1.5) / 8
                        kernel.farAbove = -(weight[1] + opposite * 1.5) / 8
                    }
                    kernels.append(kernel)
                    colours.append(own)

                    // What the sum does to the noise, for a grey subject. The
                    // variance at a photosite is signal × x + floor; dividing by
                    // its neutral, weighting, adding and multiplying back scales
                    // the two parts by these.
                    let terms: [(Float, Int, Double)] = [
                        (kernel.centre, own, 1), (kernel.beside, beside, 2), (kernel.above, above, 2),
                        (kernel.diagonal, diagonal, 4), (kernel.farBeside, own, 2), (kernel.farAbove, own, 2),
                    ]
                    for (factor, colour, count) in terms {
                        let energy = count * Double(factor) * Double(factor)
                        signal += energy / neutral[colour] * neutral[own] / 4
                        floor += energy / (neutral[colour] * neutral[colour]) * neutral[own] * neutral[own] / 4
                    }
                }
            }

            self.kernels = kernels
            gains = colours.map { 1 / (Float(neutral[$0]) * range) }
            levels = colours.map { Float(neutral[$0]) * range }
            noise = (signal, floor)
        }

        /// The sensor image with every photosite's number replaced by the one a
        /// grey subject that bright would have given it.
        ///
        /// Brightness stops at white. A highlight can run past it in red or in
        /// blue, whose photosites fill later than green's, and left to do that
        /// it would come out of a converter tinted.
        ///
        /// Several bands of rows at once, on half the cores, for the reasons
        /// `DNGRaw.decodedImage` gives; and plain pointers, for the reasons
        /// `BayerStack` does. Each band keeps only the five rows it is reading.
        func grey(from samples: [UInt16]) -> [UInt16] {
            var out = [UInt16](repeating: 0, count: width * height)
            let workers = max(1, min(height, (ProcessInfo.processInfo.activeProcessorCount + 1) / 2))
            samples.withUnsafeBufferPointer { source in
                out.withUnsafeMutableBufferPointer { target in
                    guard let from = source.baseAddress, let to = target.baseAddress else { return }
                    DispatchQueue.concurrentPerform(iterations: workers) { worker in
                        fill(rows: height * worker / workers ..< height * (worker + 1) / workers,
                             of: to, from: from)
                    }
                }
            }
            return out
        }

        private func fill(rows: Range<Int>, of out: UnsafeMutablePointer<UInt16>,
                          from samples: UnsafePointer<UInt16>) {
            // Two photosites of margin either side, mirrored about the edge, so
            // the margin's colours carry on the pattern.
            let margin = 2
            let stride = width + margin * 2
            let window = UnsafeMutablePointer<Float>.allocate(capacity: stride * 5)
            defer { window.deallocate() }

            /// The five rows go round: row `y` is always in the same place, and
            /// reading a new one overwrites the one that has been left behind.
            func place(_ y: Int) -> UnsafeMutablePointer<Float> {
                window + ((y + 5) % 5) * stride + margin
            }

            func read(_ y: Int) {
                let row = mirrored(y, in: height)
                let source = samples + row * width
                let target = place(y)
                let even = gains[(row & 1) * 2]
                let odd = gains[(row & 1) * 2 + 1]
                black.row(for: row).withUnsafeBufferPointer { levels in
                    guard let level = levels.baseAddress else { return }
                    for x in 0..<width {
                        target[x] = (Float(source[x]) - level[x]) * (x & 1 == 0 ? even : odd)
                    }
                }
                for x in 1...margin {
                    target[-x] = target[mirrored(-x, in: width)]
                    target[width - 1 + x] = target[mirrored(width - 1 + x, in: width)]
                }
            }

            for y in rows.lowerBound - 2 ..< rows.lowerBound + 2 { read(y) }

            for y in rows {
                read(y + 2)
                let farUp = place(y - 2), up = place(y - 1), here = place(y)
                let down = place(y + 1), farDown = place(y + 2)
                let target = out + y * width

                black.row(for: y).withUnsafeBufferPointer { levelsBelow in
                    guard let level = levelsBelow.baseAddress else { return }
                    for phase in 0..<2 {
                        let kernel = kernels[(y & 1) * 2 + phase]
                        let scale = levels[(y & 1) * 2 + phase]
                        var x = phase
                        while x < width {
                            var sum = here[x] * kernel.centre
                            sum += (here[x - 1] + here[x + 1]) * kernel.beside
                            sum += (up[x] + down[x]) * kernel.above
                            sum += (up[x - 1] + up[x + 1] + down[x - 1] + down[x + 1]) * kernel.diagonal
                            sum += (here[x - 2] + here[x + 2]) * kernel.farBeside
                            sum += (farUp[x] + farDown[x]) * kernel.farAbove
                            let value = (sum < 1 ? sum : 1) * scale + level[x]
                            target[x] = UInt16(min(max(value, 0), white).rounded())
                            x += 2
                        }
                    }
                }
            }
        }

        /// A place past an edge, folded back about the last photosite before it.
        private func mirrored(_ index: Int, in count: Int) -> Int {
            guard count > 2 else { return min(max(index, 0), count - 1) }
            if index < 0 { return -index }
            if index >= count { return 2 * (count - 1) - index }
            return index
        }
    }

    // MARK: - The preview

    /// Swaps each JPEG preview for one without colour. A file browser shows the
    /// preview rather than developing the negative, and would go on showing a
    /// colour photograph.
    private static func replacingPreviews(in dng: Data, with grey: (Data) -> Data?) throws -> Data {
        var file = try TIFFFile(dng)
        var changed = false
        for directory in try file.directories() {
            // A reduced image, JPEG, in one piece.
            guard let kind = directory[254], file.integer(kind, at: 0) & 1 == 1,
                  let compression = directory[259], [6, 7].contains(file.integer(compression, at: 0)),
                  let offsets = directory[273], offsets.count == 1, offsets.type == TIFFFile.long,
                  let counts = directory[279], counts.count == 1, counts.type == TIFFFile.long else { continue }
            let start = file.integer(offsets, at: 0)
            let size = file.integer(counts, at: 0)
            guard start > 0, size > 0, start + size <= file.count else { continue }

            let jpeg = try file.bytes(in: start ..< start + size) { Data($0) }
            guard let replacement = grey(jpeg), !replacement.isEmpty else { continue }
            let position = file.append(replacement)
            try file.set(offsets, to: [position])
            try file.set(counts, to: [replacement.count])
            changed = true
        }
        return changed ? file.data : dng
    }

    // MARK: - Undoing it

    /// How to get back from a black-and-white negative to the colour one.
    ///
    /// Everything `written(from:)` adds goes on the end, so what is left to
    /// remember is how long the file was and the bytes that were changed inside
    /// that: the tile table, a tag or two, the noise profile. They are written
    /// last, followed by where they start and a mark to know them by —
    ///
    ///     position (8)  length (4)  the bytes that were there    once per change
    ///     original length (8)  number of changes (4)  start (8)  mark (8)
    ///
    /// — all least significant byte first, whatever order the DNG is in.
    private struct Undo {

        private struct Change {
            var position: Int
            var bytes: Data
        }

        private static let mark: [UInt8] = Array("ITERUMBW".utf8)
        private static let trailerSize = 28

        private let originalLength: Int
        private let changes: [Change]

        /// `finished` with the way back to `original` written after it.
        static func appended(to finished: Data, original: Data) -> Data {
            var out = finished
            let start = out.count
            var count = 0
            for range in differences(finished, original) {
                out.append(littleEndian(UInt64(range.lowerBound)))
                out.append(littleEndian(UInt32(range.count)))
                out.append(original.subdata(in: original.startIndex + range.lowerBound
                                            ..< original.startIndex + range.upperBound))
                count += 1
            }
            out.append(littleEndian(UInt64(original.count)))
            out.append(littleEndian(UInt32(count)))
            out.append(littleEndian(UInt64(start)))
            out.append(contentsOf: mark)
            return out
        }

        /// Nil unless the file ends in one that makes sense.
        init?(in data: Data) {
            let base = data.startIndex
            guard data.count > Undo.trailerSize,
                  data.suffix(Undo.mark.count).elementsEqual(Undo.mark) else { return nil }
            let trailer = data.count - Undo.trailerSize
            let length = Undo.integer(in: data, at: base + trailer, bytes: 8)
            let count = Undo.integer(in: data, at: base + trailer + 8, bytes: 4)
            let start = Undo.integer(in: data, at: base + trailer + 12, bytes: 8)
            guard length > 0, length <= start, start <= trailer else { return nil }

            var changes: [Change] = []
            var at = start
            for _ in 0..<count {
                guard at + 12 <= trailer else { return nil }
                let position = Undo.integer(in: data, at: base + at, bytes: 8)
                let size = Undo.integer(in: data, at: base + at + 8, bytes: 4)
                at += 12
                guard size <= trailer - at, position <= length - size else { return nil }
                changes.append(Change(position: position,
                                      bytes: data.subdata(in: base + at ..< base + at + size)))
                at += size
            }
            originalLength = length
            self.changes = changes
        }

        func restored(from data: Data) -> Data {
            var original = Data(data.prefix(originalLength))
            for change in changes {
                original.replaceSubrange(change.position ..< change.position + change.bytes.count,
                                         with: change.bytes)
            }
            return original
        }

        /// Where the first `original.count` bytes of the two differ. Changes a
        /// few bytes apart are kept as one, since each costs twelve to record.
        private static func differences(_ finished: Data, _ original: Data) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            finished.withUnsafeBytes { new in
                original.withUnsafeBytes { old in
                    guard let new = new.baseAddress, let old = old.baseAddress else { return }
                    let block = 4096
                    // Nearly all of the file is the same, so it is compared a
                    // block at a time and looked at closely only where it isn't.
                    for start in stride(from: 0, to: original.count, by: block) {
                        let size = min(block, original.count - start)
                        guard memcmp(new + start, old + start, size) != 0 else { continue }
                        for index in start ..< start + size
                        where new.load(fromByteOffset: index, as: UInt8.self)
                            != old.load(fromByteOffset: index, as: UInt8.self) {
                            if let last = ranges.last, index - last.upperBound < 12 {
                                ranges[ranges.count - 1] = last.lowerBound ..< index + 1
                            } else {
                                ranges.append(index ..< index + 1)
                            }
                        }
                    }
                }
            }
            return ranges
        }

        private static func littleEndian<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }

        /// Clamped rather than trapping, for a length no file could have.
        private static func integer(in data: Data, at index: Int, bytes: Int) -> Int {
            var value: UInt64 = 0
            for offset in (0..<bytes).reversed() {
                value = value << 8 | UInt64(data[index + offset])
            }
            return Int(clamping: value)
        }
    }
}
