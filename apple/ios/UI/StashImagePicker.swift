import SwiftUI
import UIKit
import PhotosUI

/// System capture/selection supplies only the image; the note's Pocket placement is unchanged.
struct StashImagePicker: UIViewControllerRepresentable {
    let camera: Bool
    let choose: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(choose: choose, close: { dismiss() }) }
    func makeUIViewController(context: Context) -> UIViewController {
        if camera {
            let picker = UIImagePickerController(); picker.sourceType = .camera; picker.delegate = context.coordinator; return picker
        }
        var configuration = PHPickerConfiguration(); configuration.filter = .images; configuration.selectionLimit = 0
        let picker = PHPickerViewController(configuration: configuration); picker.delegate = context.coordinator; return picker
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate, PHPickerViewControllerDelegate {
        let choose: (UIImage) -> Void
        let close: () -> Void
        init(choose: @escaping (UIImage) -> Void, close: @escaping () -> Void) { self.choose = choose; self.close = close }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { close() }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { choose(image) }; close()
        }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            close()
            for result in results where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
                let receive = choose
                result.itemProvider.loadObject(ofClass: UIImage.self) { value, _ in
                    if let image = value as? UIImage { DispatchQueue.main.async { receive(image) } }
                }
            }
        }
    }
}
