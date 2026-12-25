//
//  CIImage+Crop.swift
//  Iterum
//

import CoreImage

extension CIImage {

    /// Crops to the largest centred frame of `aspect` and moves the result back
    /// to the origin, so the returned image has an extent of
    /// `(0, 0, width, height)`.
    ///
    /// The preview and the still both go through this, which is what makes the
    /// framing on screen match the file that lands in the camera roll. An image
    /// that has already been through it comes back as it is.
    func centerCropped(to aspect: FrameAspect) -> CIImage {
        let extent = self.extent
        guard !extent.isInfinite, !extent.isEmpty else { return self }

        let size = aspect.fitted(in: extent.size)
        let frame = CGRect(x: extent.midX - size.width / 2,
                           y: extent.midY - size.height / 2,
                           width: size.width,
                           height: size.height)

        return cropped(to: frame)
            .transformed(by: CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
    }
}
