import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Files' own window. It hands over a copy: an app that wasn't installed from the App Store isn't given the original, and there a touch on a file does nothing.
private struct FilesWindow: UIViewControllerRepresentable {
    let types: [UTType]
    let done: (URL?) -> Void

    func makeCoordinator() -> Listener { Listener(done) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        p.delegate = context.coordinator
        p.allowsMultipleSelection = false
        p.shouldShowFileExtensions = true
        return p
    }
    func updateUIViewController(_ p: UIDocumentPickerViewController, context: Context) {}

    final class Listener: NSObject, UIDocumentPickerDelegate {
        let done: (URL?) -> Void
        init(_ done: @escaping (URL?) -> Void) { self.done = done }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls.first) }
        func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { done(nil) }
    }
}

extension View {
    func pickFile(_ on: Binding<Bool>, types: [UTType] = [.item], _ got: @escaping (URL) -> Void) -> some View {
        sheet(isPresented: on) {
            FilesWindow(types: types) { u in
                on.wrappedValue = false
                if let u { got(u) }
            }
            .ignoresSafeArea()
        }
    }
}

/// A file that was sent here from another app: Files ← share ← Popcorn.
@MainActor enum SentFile {
    static func take(_ u: URL) {
        var said = "הגופן נכנס. הוא כבר בכתוביות, ויעבור גם לטלוויזיה."
        do {
            try OwnFont.take(u)
            var s = SubtitleStyle.saved
            s.face = "mine"
            s.weight = nil
            SubtitleStyle.saved = s
            Haptics.saved()
        } catch { said = (error as? OwnFont.Trouble)?.errorDescription ?? "הקובץ לא נפתח." }
        let a = UIAlertController(title: said, message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "הבנתי", style: .default))
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        top?.present(a, animated: true)
    }
}
