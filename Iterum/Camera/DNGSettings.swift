//
//  DNGSettings.swift
//  Iterum
//
//  The look, written inside the negative.
//
//  Adobe keeps a DNG's develop settings in the file rather than in a sidecar
//  beside it, and Lightroom on a phone reads them from nowhere else. So a
//  negative that carries its settings is one file that can be sent anywhere,
//  and one that doesn't is a negative without its look.
//
//  They go in as an XMP packet, which TIFF has a tag for, in the first
//  directory of the file. This used to be asked of ImageIO, which may or may
//  not author a DNG container. The bytes are the same ones the sidecar holds.
//

import Foundation

enum DNGSettings {

    private static let packetTag: UInt16 = 700

    /// What Camera Raw's settings are filed under, and so how a packet that
    /// has some is told from one that doesn't.
    private static let namespace = "http://ns.adobe.com/camera-raw-settings/1.0/"

    /// The same DNG carrying `xmp`.
    ///
    /// Settings already in the file are replaced whole: a version made from a
    /// stored negative starts with the ones it was stored with, and those are
    /// what is being changed. A packet about something else is kept, with the
    /// settings added to it.
    static func embedding(_ xmp: String, into dng: Data) throws -> Data {
        var file = try TIFFFile(dng)
        guard let first = try file.directories().first else { throw TIFFFile.Failure.malformed }

        var packet = xmp
        if let existing = self.packet(in: first, of: file), !existing.contains(namespace),
           let merged = adding(xmp, to: existing) {
            packet = merged
        }

        try file.rewrite(first, setting: packetTag, to: Data(packet.utf8))
        return file.data
    }

    /// Whether a negative has its look inside it.
    static func areEmbedded(in dng: Data) -> Bool {
        guard let file = try? TIFFFile(dng),
              let first = try? file.directories().first,
              let packet = packet(in: first, of: file) else { return false }
        return packet.contains(namespace)
    }

    private static func packet(in directory: TIFFFile.Directory, of file: TIFFFile) -> String? {
        directory[packetTag].map { file.string($0) }
    }

    /// `existing` with the description in `xmp` put in as its last one. A
    /// packet may hold any number, all about the same file.
    private static func adding(_ xmp: String, to existing: String) -> String? {
        guard let start = xmp.range(of: "<rdf:Description"),
              let end = xmp.range(of: "</rdf:Description>", options: .backwards),
              let close = existing.range(of: "</rdf:RDF>", options: .backwards) else { return nil }
        return existing.replacingCharacters(in: close.lowerBound..<close.lowerBound,
                                            with: xmp[start.lowerBound..<end.upperBound] + "\n ")
    }
}
