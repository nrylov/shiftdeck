import AppKit
import ImageIO
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

struct SessionImage: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let data: Data

    var base64: String { data.base64EncodedString() }

    init(file: URL) throws {
        name = file.lastPathComponent
        let accessed = file.startAccessingSecurityScopedResource()
        defer { if accessed { file.stopAccessingSecurityScopedResource() } }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1400
              ] as CFDictionary) else {
            throw DeckError("Choose an image under 32 MB.")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw DeckError("Couldn’t prepare this image.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= 750_000 else {
            throw DeckError("This image is too large to attach.")
        }
        data = output as Data
    }
}

struct SessionComposer: View {
    let provider: String
    @Binding var draft: String
    @Binding var images: [SessionImage]
    let canAttachImages: Bool
    let running: Bool
    let submitting: Bool
    var queueLabel: String?
    var stop: (() -> Void)?
    var steer: (() -> Void)?
    let send: () -> Void
    @State private var attachmentError: String?

    private var hasInput: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !images.isEmpty {
                HStack(spacing: 7) {
                    ForEach(images) { image in
                        HStack(spacing: 5) {
                            Image(systemName: "photo")
                            Text(image.name).lineLimit(1).help(image.name)
                            Button { images.removeAll { $0.id == image.id } } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.plain).accessibilityLabel("Remove \(image.name)")
                        }.font(.caption).padding(6).background(panel, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            if let attachmentError { Text(attachmentError).font(.caption).foregroundStyle(.orange) }
            TextEditor(text: $draft)
                .font(.body).scrollContentBackground(.hidden)
                .frame(minHeight: 58, idealHeight: 74, maxHeight: 112)
                .padding(5).background(ink, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Message \(provider)")
            HStack(spacing: 8) {
                if canAttachImages {
                    Button { attach() } label: { Label("Attach image", systemImage: "paperclip") }
                        .disabled(images.count >= 3 || submitting)
                }
                Spacer()
                if running, let stop { Button("Stop", action: stop) }
                if running, let steer {
                    Button("Steer", action: steer).disabled(submitting || !hasInput)
                }
                Button(running ? queueLabel ?? "Send" : "Send", action: send)
                    .buttonStyle(DeckPrimaryButton()).keyboardShortcut(.return, modifiers: .command)
                    .disabled(submitting || !hasInput || (running && queueLabel == nil))
            }
        }
    }

    private func attach() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        attachmentError = nil
        for file in picker.urls.prefix(max(0, 3 - images.count)) {
            do {
                let item = try SessionImage(file: file)
                guard images.reduce(item.data.count, { $0 + $1.data.count }) <= 1_500_000 else {
                    throw DeckError("Use smaller images or remove an attachment before adding another.")
                }
                images.append(item)
            } catch { attachmentError = error.localizedDescription }
        }
    }
}
