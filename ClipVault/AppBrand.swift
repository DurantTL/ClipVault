import SwiftUI

struct AppBrand {
  // MARK: User-visible brand — update these when the product is renamed.
  //
  // Rename checklist for items that cannot flow through this file:
  // - SlateBox.xcodeproj/project.pbxproj: PRODUCT_NAME, INFOPLIST_KEY_CFBundleDisplayName,
  //   INFOPLIST_KEY_NSRemovableVolumesUsageDescription text, bundle IDs (com.slatebox.mac / .tests)
  // - Xcode scheme name (SlateBox)
  // - .github/workflows/build.yml scheme/name references
  // - README.md, ROADMAP.md, TESTING.md titles and prose
  static let appName = "SlateBox"
  static let tagline = "Ingest. Verify. Cull. Hand off."

  // MARK: Stable on-disk / internal identifiers — NEVER change these on a rename.
  //
  // These are permanent format identifiers, independent of the product name.
  // Existing projects on user disks must remain openable forever (safety rule 14),
  // so the legacy "clipvault" spelling is intentional and load-bearing.
  static let metadataFileName = ".clipvault-project.json"
  static let cacheFolderName = ".clipvault-cache"
  static let partialFileSuffix = ".clipvault-partial"
  static let partialManifestSuffix = ".clipvault-partial.json"
  static let previewCacheFolderName = "ClipVault"
}

struct AppHeaderView: View {
  var subtitle: String = AppBrand.tagline
  var logoSize: CGFloat = 64

  var body: some View {
    HStack(spacing: 16) {
      LogoMarkView(size: logoSize)

      VStack(alignment: .leading, spacing: 4) {
        Text(AppBrand.appName)
          .font(.brand(logoSize * 0.44))
        Text(subtitle)
          .foregroundStyle(Color.brandMuted)
      }
    }
  }
}

struct CardContainer<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    content
      .padding(16)
      .background(Color.brandPale, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
  }
}
