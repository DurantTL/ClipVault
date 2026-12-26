import AppKit
import SwiftUI

// The look shared by every screen. Colors come in light and dark pairs, and
// text pairs are chosen to stay readable on the fill they are used with.

extension Color {
  /// Filled buttons and bars, with white text on top.
  static let brandTeal = Color(light: 0x0B6E6A, dark: 0x147D76)
  /// Teal text, icons and outlines on the page.
  static let brandText = Color(light: 0x0B6E6A, dark: 0x74D3CA)
  static let brandPage = Color(light: 0xFFFFFF, dark: 0x101C1F)
  static let brandPale = Color(light: 0xE4F0EF, dark: 0x1C2F32)
  static let brandInk = Color(light: 0x14272B, dark: 0xE9F2F2)
  static let brandMuted = Color(light: 0x4A5F64, dark: 0xA6BABD)
  static let brandLine = Color(light: 0xCFDCDC, dark: 0x304649)
  static let brandWarning = Color(light: 0x7A4300, dark: 0xFFC97A)
  /// The outline of anything that can be clicked or typed in. It has to stand
  /// out at least 3 to 1 from the page, unlike `brandLine`, which only divides.
  static let brandEdge = Color(light: 0x6F8789, dark: 0x64807F)
  static let brandGood = Color(light: 0x1F6B3A, dark: 0x86DDA0)
  static let brandDanger = Color(light: 0xA3281F, dark: 0xFFA197)
  static let brandStar = Color(light: 0xB86E00, dark: 0xFFCC4D)

  init(light: UInt32, dark: UInt32) {
    self.init(nsColor: NSColor(name: nil) { appearance in
      NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
    })
  }
}

extension NSColor {
  convenience init(hex: UInt32) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }
}

/// One set of corners, so nested shapes line up.
enum BrandRadius {
  static let card: CGFloat = 14
  static let control: CGFloat = 10
  static let picture: CGFloat = 9
  static let compact: CGFloat = 7
}

extension Font {
  /// Headings use a typeface that ships with macOS; everything else is the system font.
  static func brand(_ size: CGFloat) -> Font { .custom("AvenirNext-Heavy", fixedSize: size) }
}

extension CullStatus {
  var fill: Color {
    switch self {
    case .keep: return .brandTeal
    case .maybe: return Color(light: 0xFADFAB, dark: 0x5C4210)
    case .reject: return Color(light: 0xF3D5CF, dark: 0x5E2B26)
    case .unrated: return .brandPale
    }
  }

  var ink: Color {
    switch self {
    case .keep: return .white
    case .maybe: return Color(light: 0x653800, dark: 0xFFE3AE)
    case .reject: return Color(light: 0x741F1A, dark: 0xFFD8D2)
    case .unrated: return .brandMuted
    }
  }
}

/// Follows the appearance and accent chosen in Settings. Windows made outside
/// the main scene need this too.
struct BrandAppearance: ViewModifier {
  @AppStorage("appAppearance") private var appearanceRaw = AppAppearance.system.rawValue
  @AppStorage("appAccentColor") private var accentRaw = AppAccentColor.standard.rawValue

  func body(content: Content) -> some View {
    content
      .preferredColorScheme((AppAppearance(rawValue: appearanceRaw) ?? .system).colorScheme)
      .tint((AppAccentColor(rawValue: accentRaw) ?? .standard).color)
  }
}

/// Every button in the app uses this in one of three sizes: compact for rows of
/// tools and side panels, regular for the actions of a screen, and large for the
/// one question in Simple view.
struct BrandButtonStyle: ButtonStyle {
  enum Kind { case primary, secondary }
  enum Size { case compact, regular, large }
  var kind = Kind.primary
  var size = Size.regular

  func makeBody(configuration: Configuration) -> some View {
    Look(configuration: configuration, kind: kind, size: size)
  }

  private struct Look: View {
    let configuration: ButtonStyleConfiguration
    let kind: Kind
    let size: Size
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      configuration.label
        .font(font)
        .lineLimit(1)
        .foregroundStyle(ink)
        .padding(.horizontal, inset)
        .frame(minHeight: height)
        .background(fill, in: shape)
        .overlay(shape.fill(Color.black.opacity(shade)))
        .overlay(shape.strokeBorder(edge, lineWidth: size == .compact ? 1 : 1.5))
        .contentShape([.interaction, .focusEffect], shape)
        .onHover { hovering = $0 }
    }

    private var font: Font {
      switch size {
      case .compact: return .system(size: 13, weight: .semibold)
      case .regular: return .system(size: 14, weight: .bold)
      case .large: return .system(size: 18, weight: .bold)
      }
    }

    private var height: CGFloat { size == .compact ? 26 : size == .regular ? 36 : 54 }
    private var inset: CGFloat { size == .compact ? 10 : size == .regular ? 16 : 30 }

    private var radius: CGFloat {
      switch size {
      case .compact: return BrandRadius.compact
      case .regular: return BrandRadius.control
      case .large: return BrandRadius.card
      }
    }

    // A disabled button turns gray instead of fading, so its label stays readable.
    private var ink: Color {
      guard isEnabled else { return .brandMuted }
      return kind == .primary ? .white : .brandInk
    }

    private var fill: Color {
      guard isEnabled else { return kind == .primary ? .brandLine : .clear }
      if kind == .primary { return .brandTeal }
      return hovering ? .brandPale : .brandPage
    }

    private var edge: Color {
      guard isEnabled else { return kind == .primary ? .clear : .brandLine }
      if kind == .primary { return .clear }
      return hovering ? .brandText : .brandEdge
    }

    private var shade: Double {
      guard isEnabled else { return 0 }
      if configuration.isPressed { return 0.18 }
      return hovering && kind == .primary ? 0.1 : 0
    }
  }
}

/// A quiet button that reads as a link, in the app's teal.
struct BrandLinkButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }

  private struct Look: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
      configuration.label
        .fontWeight(.semibold)
        .underline(hovering && isEnabled)
        .foregroundStyle(isEnabled ? Color.brandText : .brandMuted)
        .opacity(configuration.isPressed ? 0.6 : 1)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
  }
}

extension ButtonStyle where Self == BrandButtonStyle {
  static var brand: BrandButtonStyle { BrandButtonStyle() }
  static var brandLarge: BrandButtonStyle { BrandButtonStyle(size: .large) }
  static var brandSecondary: BrandButtonStyle { BrandButtonStyle(kind: .secondary) }
  static var brandSecondaryLarge: BrandButtonStyle { BrandButtonStyle(kind: .secondary, size: .large) }
  static var brandCompact: BrandButtonStyle { BrandButtonStyle(kind: .secondary, size: .compact) }
  static var brandCompactPrimary: BrandButtonStyle { BrandButtonStyle(size: .compact) }
}

extension ButtonStyle where Self == BrandLinkButtonStyle {
  static var brandLink: BrandLinkButtonStyle { BrandLinkButtonStyle() }
}

/// A menu that looks like the buttons beside it.
struct BrandMenu<Content: View>: View {
  let title: String
  var size = BrandButtonStyle.Size.compact
  @ViewBuilder let content: () -> Content

  var body: some View {
    Menu(content: content) {
      HStack(spacing: 6) {
        Text(title)
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
      }
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(BrandButtonStyle(kind: .secondary, size: size))
    .fixedSize()
  }
}

/// Two or more choices side by side with one always on.
struct BrandSegmented<Value: Hashable>: View {
  struct Option {
    let value: Value
    let title: String
  }

  let label: String
  let options: [Option]
  @Binding var selection: Value

  var body: some View {
    HStack(spacing: 3) {
      ForEach(options, id: \.value) { option in
        Segment(title: option.title, isOn: option.value == selection) { selection = option.value }
      }
    }
    .padding(3)
    .background(Color.brandPale, in: RoundedRectangle(cornerRadius: BrandRadius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: BrandRadius.control, style: .continuous).strokeBorder(Color.brandEdge))
    .fixedSize()
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
  }

  private struct Segment: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: BrandRadius.compact, style: .continuous)
      Button(action: action) {
        Text(title)
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(isOn ? Color.white : .brandInk)
          .padding(.horizontal, 14)
          .frame(height: 30)
          .background(isOn ? Color.brandTeal : hovering ? .brandPage : .clear, in: shape)
          .contentShape([.interaction, .focusEffect], shape)
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .accessibilityAddTraits(isOn ? .isSelected : [])
    }
  }
}

/// Places controls in a row and continues on the next line when it is full, so
/// none are cut off at the edge.
struct WrapLayout: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let points = arrange(subviews, width: bounds.width).points
    for (subview, point) in zip(subviews, points) {
      subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
    }
  }

  private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
    var points: [CGPoint] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var widest: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      points.append(CGPoint(x: x, y: y))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
      widest = max(widest, x - spacing)
    }
    return (points, CGSize(width: widest, height: y + rowHeight))
  }
}

/// The app's own icon, so the logo inside the app always matches the Dock.
struct LogoMarkView: View {
  var size: CGFloat = 72

  var body: some View {
    Image(nsImage: NSApp.applicationIconImage)
      .resizable()
      .interpolation(.high)
      .frame(width: size, height: size)
      // The icon file has white corners and edges, which show on a dark page.
      .scaleEffect(1.05)
      .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
      .accessibilityLabel("\(AppBrand.appName) logo")
  }
}

struct BrandProgressBar: View {
  let value: Double
  var height: CGFloat = 14

  var body: some View {
    GeometryReader { space in
      ZStack(alignment: .leading) {
        Capsule().fill(Color(light: 0xDFE8E8, dark: 0x2B4144))
        Capsule().fill(Color.brandText).frame(width: space.size.width * min(1, max(0, value)))
      }
    }
    .frame(height: height)
    .accessibilityElement()
    .accessibilityValue("\(Int(min(1, max(0, value)) * 100)) percent")
  }
}

/// A drawing of the camera card that changes with the copy.
struct CameraCardArt: View {
  enum Phase: Equatable {
    case ready, copying, done, attention

    var backdrop: Color {
      switch self {
      case .ready: return Color(light: 0xCFE0E4, dark: 0x1E3439)
      case .copying, .attention: return Color(light: 0xF7C873, dark: 0x5A3E0C)
      case .done: return Color(light: 0xA5D8D1, dark: 0x14504B)
      }
    }

    fileprivate var shell: Color {
      switch self {
      case .ready: return Color(hexValue: 0x2B4149)
      case .copying, .attention: return Color(hexValue: 0x8A4B00)
      case .done: return Color(hexValue: 0x0B6E6A)
      }
    }
  }

  let phase: Phase

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / 260, size.height / 330)
      context.scaleBy(x: scale, y: scale)
      var shell = Path()
      shell.move(to: CGPoint(x: 36, y: 20))
      shell.addLine(to: CGPoint(x: 176, y: 20))
      shell.addLine(to: CGPoint(x: 236, y: 80))
      shell.addArc(tangent1End: CGPoint(x: 236, y: 314), tangent2End: CGPoint(x: 18, y: 314), radius: 18)
      shell.addArc(tangent1End: CGPoint(x: 18, y: 314), tangent2End: CGPoint(x: 18, y: 20), radius: 18)
      shell.addArc(tangent1End: CGPoint(x: 18, y: 20), tangent2End: CGPoint(x: 176, y: 20), radius: 18)
      shell.closeSubpath()
      context.fill(shell, with: .color(phase.shell))
      for contact in 0..<5 {
        let rect = CGRect(x: 52 + contact * 24, y: 34, width: 14, height: 44)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Color(hexValue: 0xF4C95D)))
      }
      context.fill(
        Path(roundedRect: CGRect(x: 42, y: 112, width: 170, height: 168), cornerRadius: 12), with: .color(.white))
      draw(in: context)
    }
    .aspectRatio(260.0 / 330.0, contentMode: .fit)
    .accessibilityHidden(true)
  }

  private func draw(in context: GraphicsContext) {
    func line(_ points: [(CGFloat, CGFloat)], _ color: Color, _ width: CGFloat) {
      var path = Path()
      path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
      context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    switch phase {
    case .ready:
      let soft = Color(hexValue: 0x9FB8B8)
      line([(66, 150), (188, 150)], soft, 9)
      line([(66, 176), (188, 176)], soft, 9)
      line([(66, 202), (142, 202)], soft, 9)
      context.fill(Path(ellipseIn: CGRect(x: 62, y: 234, width: 24, height: 24)), with: .color(Color(hexValue: 0x0B6E6A)))
    case .copying:
      line([(127, 150), (127, 238)], phase.shell, 22)
      line([(91, 204), (127, 240), (163, 204)], phase.shell, 22)
    case .done:
      line([(82, 198), (116, 232), (176, 162)], phase.shell, 22)
    case .attention:
      line([(127, 146), (127, 206)], phase.shell, 22)
      line([(127, 244), (127, 245)], phase.shell, 22)
    }
  }
}

private extension Color {
  init(hexValue: UInt32) { self.init(nsColor: NSColor(hex: hexValue)) }
}
