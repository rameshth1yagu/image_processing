import SwiftUI
import UIKit

/// A video tile in the hidden album, with its length.
struct VideoThumb: View {
    let client: GatewayClient
    let key: String
    let item: VideoItem
    let onLocked: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                Label("\(Int(item.seconds.rounded())) s", systemImage: "play.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(5)
            }
            .task {
                do {
                    image = try await client.videoThumb(item, key: key)
                } catch GatewayError.galleryLocked {
                    onLocked()
                } catch {}
            }
    }
}
