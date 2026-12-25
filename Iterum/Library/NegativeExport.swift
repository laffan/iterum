//
//  NegativeExport.swift
//  Iterum
//
//  A negative as one file to send.
//
//  Share RAW used to send the DNG and its sidecar together. A share extension
//  is offered, unless it says otherwise, only when it takes everything being
//  shared, and an app that takes photographs has no reason to take an XMP file
//  — so the second file is what could keep Lightroom off the sheet. It would
//  have had no use for it there anyway: Lightroom on a phone reads the settings
//  inside a DNG and no others.
//
//  So what goes out is the DNG alone, with its look inside it. One that was
//  stored before the look went in every time has it put into a copy on the way,
//  and the stored file is left as it was.
//

import Foundation

enum NegativeExport {

    struct Negative {
        let raw: URL
        let xmp: URL?
    }

    /// How long a copy is kept. What it was handed to may still be reading it
    /// after the sheet has gone.
    private static let lifetime: TimeInterval = 60 * 60

    /// A file for each negative, in the order given. Reads and may write tens
    /// of megabytes for each, so not for the main thread.
    static func files(for negatives: [Negative]) -> [URL] {
        let copies = FileManager.default.temporaryDirectory
            .appendingPathComponent("Negatives", isDirectory: true)
        clear(copies)
        let folder = copies.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return negatives.map { negative in
            autoreleasepool { copy(of: negative, in: folder) ?? negative.raw }
        }
    }

    /// A copy with its look inside it, or nil for a negative that is fine as it
    /// is or can't be made any better.
    private static func copy(of negative: Negative, in folder: URL) -> URL? {
        guard let xmpURL = negative.xmp,
              let dng = try? Data(contentsOf: negative.raw, options: .mappedIfSafe),
              !DNGSettings.areEmbedded(in: dng),
              let xmp = try? String(contentsOf: xmpURL, encoding: .utf8),
              let embedded = try? DNGSettings.embedding(xmp, into: dng) else { return nil }

        // Under its own name, which is what it will be called where it lands.
        let url = folder.appendingPathComponent(negative.raw.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try embedded.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Throws away the copies made for shares that are long over.
    private static func clear(_ copies: URL) {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: copies,
                                                        includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let made = (try? manager.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date
            if let made, Date().timeIntervalSince(made) < lifetime { continue }
            try? manager.removeItem(at: folder)
        }
    }
}
