import AppKit
import SwiftUI

struct ClipCardView: View {
  let clip: Clip
  let selected: Bool
  let canPreview: Bool
  let thumbnailURL: URL?
  let preview: () -> Void
  let rate: (Int) -> Void
  @State private var hovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ZStack(alignment: .bottomLeading) {
        thumbnail
          .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))

        LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
          .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))

        StatusBadge(status: clip.cullStatus)
          .padding(8)
          .opacity(hovering ? 0 : 1)

        VStack {
          HStack {
            Spacer()
            DestinationVerificationBadge(clip: clip)
          }
          Spacer()
          if hovering {
            // The smallest cards only have room for Preview; the stars are below.
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 4) {
                previewButton
                Spacer(minLength: 4)
                quickButton("5★", 5)
                quickButton("3★", 3)
                quickButton("1★", 1)
              }
              HStack {
                previewButton
                Spacer(minLength: 0)
              }
            }
            .padding(8)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
          }
        }
      }
      .aspectRatio(16 / 9, contentMode: .fit)

      Text(clip.currentFilename)
        .font(.headline)
        .lineLimit(1)
        .truncationMode(.middle)

      HStack(spacing: 8) {
        StarRatingView(rating: clip.rating, onRate: rate)
        Spacer()
        if let quality = clip.analysisQualityScore {
          Text("Q \(Int(quality))")
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(qualityColor(quality).opacity(0.16), in: Capsule())
            .foregroundStyle(qualityColor(quality))
            .help("Analysis quality score from focus, stability, and exposure")
        }
      }

      HStack(spacing: 8) {
        Label(DurationFormatterUtil.string(clip.duration), systemImage: "timer")
        Spacer()
        Text(metadataSummary)
          .lineLimit(1)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(hovering || selected ? Color.brandPale : .brandPage)
    .overlay(
      RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous)
        .strokeBorder(selected ? Color.brandText : .brandLine, lineWidth: selected ? 3 : 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
    .onHover { hovering = $0 }
  }

  @ViewBuilder private var thumbnail: some View {
    if let thumbnailURL, let image = ThumbnailImageCache.shared.image(for: thumbnailURL) {
      Image(nsImage: image)
        .resizable()
        .scaledToFill()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    } else {
      ZStack {
        RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous)
          .fill(Color.brandPale)
        VStack(spacing: 8) {
          Image(systemName: placeholderIcon)
            .font(.system(size: 34, weight: .semibold))
          Text(thumbnailPlaceholderText)
            .font(.caption)
        }
        .foregroundStyle(.secondary)
      }
    }
  }

  private var thumbnailPlaceholderText: String {
    if clip.copyStatus == .pending || clip.copyStatus == .copying {
      return "Pending — not copied yet"
    }
    if clip.thumbnailStatus == .generating {
      return "Generating thumbnail…"
    }
    if clip.thumbnailStatus == .failed {
      return "Thumbnail unavailable"
    }
    return "Video thumbnail pending"
  }

  private var placeholderIcon: String {
    if clip.copyStatus == .pending || clip.copyStatus == .copying { return "clock" }
    if clip.thumbnailStatus == .failed { return "exclamationmark.triangle.fill" }
    if clip.thumbnailStatus == .generating { return "hourglass" }
    return "video"
  }

  private var metadataSummary: String {
    let resolution = clip.width.map { width in "\(width)p" } ?? "Video"
    let rate = clip.frameRate.map { String(format: "%.0fp", $0) } ?? ""
    return [resolution, rate].filter { !$0.isEmpty }.joined(separator: " • ")
  }

  private func quickButton(_ title: String, _ rating: Int) -> some View {
    Button { rate(rating) } label: { Text(title).padding(.horizontal, -4) }
      .buttonStyle(.brandCompact)
      .help("Rate \(rating) of 5")
      .accessibilityLabel("Rate \(rating) of 5")
  }

  private var previewButton: some View {
    Button("Preview", systemImage: "play.fill", action: preview)
      .labelStyle(.iconOnly)
      .buttonStyle(.brandCompactPrimary)
      .disabled(!canPreview)
      .help("Preview (Space)")
  }

  private func qualityColor(_ quality: Double) -> Color {
    if quality >= 75 { return .brandGood }
    if quality >= 45 { return .brandWarning }
    return .brandDanger
  }
}

struct StarRatingView: View {
  let rating: Int
  var onRate: ((Int) -> Void)?

  var body: some View {
    HStack(spacing: 0) {
      ForEach(1...5, id: \.self) { star in
        Image(systemName: star <= rating ? "star.fill" : "star")
          .font(.caption)
          .foregroundStyle(star <= rating ? Color.brandStar : .brandEdge)
          .frame(width: 16, height: 22)
          .contentShape(Rectangle())
          .onTapGesture {
            // Clicking the current rating clears it back to unrated.
            onRate?(star == rating ? 0 : star)
          }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Rating")
    .accessibilityValue(rating == 0 ? "Unrated" : "\(rating) of 5")
    .accessibilityAdjustableAction { direction in
      onRate?(min(5, max(0, rating + (direction == .increment ? 1 : -1))))
    }
  }
}

/// Shows per-destination verification when a clip has backups; otherwise the
/// single verification badge.
struct DestinationVerificationBadge: View {
  let clip: Clip

  var body: some View {
    if let text = clip.destinationBadgeText {
      Label(text, systemImage: clip.hasDestinationAttention ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
        .font(.caption2.bold())
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.thinMaterial, in: Capsule())
        .padding(8)
    } else if clip.verificationStatus == .verified {
      // Say which guarantee this is: a size check is not a content check.
      let isChecksum = clip.primaryVerificationMethodLabel == VerificationMethod.sha256.label
      Label(
        "Verified · \(clip.primaryVerificationMethodLabel)",
        systemImage: isChecksum ? "checkmark.seal.fill" : "checkmark.circle"
      )
      .font(.caption2.bold())
      .padding(.horizontal, 7)
      .padding(.vertical, 4)
      .background(.thinMaterial, in: Capsule())
      .padding(8)
    } else {
      VerificationBadge(status: clip.verificationStatus)
    }
  }
}

struct VerificationBadge: View {
  let status: VerificationStatus

  var body: some View {
    Label(status.rawValue.capitalized, systemImage: icon)
      .font(.caption2.bold())
      .padding(.horizontal, 7)
      .padding(.vertical, 4)
      .background(.thinMaterial, in: Capsule())
      .padding(8)
  }

  private var icon: String {
    switch status {
    case .verified: return "checkmark.seal.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .pending: return "clock"
    case .copied: return "doc.on.doc.fill"
    }
  }
}

struct StatusBadge: View {
  let status: CullStatus

  var body: some View {
    Text(status.label)
      .font(.callout.bold())
      .padding(.horizontal, 10)
      .padding(.vertical, 3)
      .foregroundStyle(status.ink)
      .background(status.fill, in: RoundedRectangle(cornerRadius: BrandRadius.compact, style: .continuous))
  }
}
