import RadioKit
import SwiftUI

struct ArtworkImage: View {
  let artwork: RadioArtwork?
  var cornerRadius: Double = 12

  var body: some View {
    Group {
      if let image = artwork?.image {
        #if canImport(UIKit)
          Image(uiImage: image)
            .resizable()
            .scaledToFill()
        #else
          Image(nsImage: image)
            .resizable()
            .scaledToFill()
        #endif
      } else {
        ZStack {
          Color.white.opacity(0.12)
          Image(systemName: "antenna.radiowaves.left.and.right")
            .font(.largeTitle)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .clipShape(.rect(cornerRadius: cornerRadius))
    .overlay {
      RoundedRectangle(cornerRadius: cornerRadius)
        .stroke(.white.opacity(0.18), lineWidth: 0.5)
        .accessibilityHidden(true)
    }
  }
}
