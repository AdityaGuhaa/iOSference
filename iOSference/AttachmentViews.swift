import SwiftUI

struct AttachmentImage: View {
    enum Source: Equatable { case data(Data), file(URL) }
    let source: Source
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: source) {
                let source = source
                image = await Task.detached {
                    let full = switch source {
                    case .data(let data): UIImage(data: data)
                    case .file(let url): UIImage(contentsOfFile: url.path)
                    }
                    guard let full, full.size.width > 0, full.size.height > 0 else { return nil }
                    let scale = 600 / min(full.size.width, full.size.height)
                    return scale >= 1 ? full : full.preparingThumbnail(of: CGSize(width: full.size.width * scale, height: full.size.height * scale))
                }.value
            }
            .accessibilityLabel("Picture")
    }
}

struct DocumentChip: View {
    let name: String
    let note: String?
    /// Leaves room for a remove button in the corner.
    var isRemovable = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text.fill").font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(note ?? "Document").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, isRemovable ? 30 : 14)
        .frame(height: 64)
        .frame(maxWidth: 240, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Offers the extra download a model needs to see pictures.
struct VisionSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let model = app.active {
            let state = app.models.state(model.vision.id)
            VStack(spacing: 14) {
                Image(systemName: "photo.badge.arrow.down").font(.system(size: 44)).padding(.bottom, 6)
                Text("Let \(model.name) \(model.size) See Images").font(.title2.bold()).multilineTextAlignment(.center)
                Text("This is a one-time \(model.vision.size) download. Your photos are read on this iPhone and never leave it.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer(minLength: 0)
                switch state {
                case .downloading(let part):
                    ProgressView(value: part)
                    Button("Cancel Download") { app.models.cancel(model.vision) }.buttonStyle(.wide(filled: false))
                case .checking: Button("Checking Download…") {}.buttonStyle(.wide).disabled(true)
                case .ready: Button("Done") { dismiss() }.buttonStyle(.wide)
                case .missing: Button("Download") { app.models.download(model.vision) }.buttonStyle(.wide)
                case .failed(let reason):
                    Text(reason).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { app.models.download(model.vision) }.buttonStyle(.wide)
                }
            }
            .padding(24)
            .padding(.top, 16)
            .animation(.smooth, value: state)
            .presentationDetents([.height(380)])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
        }
    }
}

struct CameraView: UIViewControllerRepresentable {
    let onPhoto: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let view: CameraView
        init(_ view: CameraView) { self.view = view }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9) { view.onPhoto(data) }
            view.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { view.dismiss() }
    }
}
