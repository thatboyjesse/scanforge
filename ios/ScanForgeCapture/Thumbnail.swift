import QuickLookThumbnailing
import SwiftUI
import UIKit

/// Small preview of a file: QuickLook renders model.usdz as a 3D snapshot and HEIC photos as images.
struct Thumbnail: View {
    let url: URL?
    var placeholder = "cube.transparent"
    /// Photos fill their frame on a grey tile; models fit inside it with no tile, so the
    /// transparent render floats on whatever is behind it.
    var isModel = false

    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if image == nil || !isModel {
                    Rectangle().fill(Color(.secondarySystemBackground))
                }
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: isModel ? .fit : .fill)
                        .padding(isModel ? 8 : 0)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    Image(systemName: placeholder)
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .task(id: cacheKey) { await load(size: proxy.size) }
        }
    }

    /// Path + modification date, so a rebuilt model gets a fresh thumbnail.
    private var cacheKey: String? {
        guard let url else { return nil }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return "\(url.path)|\(modified.timeIntervalSince1970)"
    }

    private func load(size: CGSize) async {
        guard let url, let key = cacheKey, size.width > 0 else { image = nil; return }
        if let cached = Self.cache.object(forKey: key as NSString) {
            image = cached
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return }
        Self.cache.setObject(thumbnail.uiImage, forKey: key as NSString)
        image = thumbnail.uiImage
    }

    private static let cache = NSCache<NSString, UIImage>()
}
