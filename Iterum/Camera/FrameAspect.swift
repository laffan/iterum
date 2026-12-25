//
//  FrameAspect.swift
//  Iterum
//
//  The two shapes a photograph can be, and the one rule for finding either in
//  a frame: the short side whole, the long side cut to length, the middle kept.
//
//  It is written once and used by everything that crops — the preview, the
//  JPEG, the default crop in the DNG and the fractions in its sidecar — since
//  the whole point of a viewfinder is that those four agree.
//

import Foundation

enum FrameAspect: String, Codable, CaseIterable {

    /// 1:1, and what every frame was before there was a choice.
    case square
    /// 4:5: four across and five down with the phone upright, five across and
    /// four down with it on its side.
    case fourFive

    /// The long side over the short one.
    var ratio: Double {
        switch self {
        case .square:   return 1
        case .fourFive: return 1.25
        }
    }

    /// As it is written on the camera and said by VoiceOver.
    var name: String {
        switch self {
        case .square:   return "1:1"
        case .fourFive: return "4:5"
        }
    }

    /// The largest frame of this shape inside `size`, its long side along
    /// `size`'s long side.
    ///
    /// Which way up it is comes from what it is cut from, so it is the same
    /// part of the picture before a negative is turned upright and after. A
    /// frame already this shape comes back as it is.
    func fitted(in size: CGSize) -> CGSize {
        let short = min(size.width, size.height)
        let long = min(max(size.width, size.height), short * CGFloat(ratio))
        return size.width >= size.height
            ? CGSize(width: long, height: short)
            : CGSize(width: short, height: long)
    }
}
