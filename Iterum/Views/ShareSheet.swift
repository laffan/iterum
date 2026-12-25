//
//  ShareSheet.swift
//  Iterum
//

import SwiftUI
import UIKit

/// Hands one or more files to the system share sheet.
///
/// All of one kind: an app that takes photographs may not be offered at all for
/// a photograph with something else beside it.
struct ShareSheet: UIViewControllerRepresentable {

    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// `sheet(item:)` needs something Identifiable, and a bare URL isn't.
struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]

    init(_ urls: [URL]) {
        self.urls = urls
    }
}
