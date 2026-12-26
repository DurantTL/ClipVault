import SwiftUI

struct HomeView: View {
  @EnvironmentObject var settings: AppSettings
  @StateObject var vm = HomeViewModel()
  let openProject: (ClipVaultProject) -> Void
  @AppStorage(ViewMode.storageKey) private var viewModeRaw = ViewMode.simple.rawValue

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        welcome
        VStack(alignment: .leading, spacing: 18) {
          if let error = vm.error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.brandDanger)
          }
          Text("Recent projects").font(.brand(24)).foregroundStyle(Color.brandInk)
          if vm.summaries.isEmpty {
            Text("Projects appear here after you copy your first card.")
              .font(.title3)
              .foregroundStyle(Color.brandMuted)
          }
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 20, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(vm.summaries) { summary in
              ProjectCard(
                summary: summary,
                open: { if let project = vm.loadRecent(path: summary.path) { openProject(project) } },
                reveal: { vm.reveal(path: summary.path) },
                remove: { vm.removeRecent(path: summary.path) })
            }
          }
        }
        .padding(32)
      }
    }
    .background(Color.brandPage)
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      vm.refreshIfChanged()
    }
  }

  private var welcome: some View {
    HStack(spacing: 0) {
      CameraCardArt(phase: .ready)
        .frame(height: 210)
        .padding(.vertical, 34)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(CameraCardArt.Phase.ready.backdrop)
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 10) {
          LogoMarkView(size: 34)
          Text(AppBrand.appName).font(.system(size: 17, weight: .bold))
          Spacer()
          // This screen is the same in both views, so say what the switch does.
          Text(viewModeRaw == ViewMode.full.rawValue ? "Every control when copying and reviewing" : "Only what you need when copying and reviewing")
            .font(.callout)
            .foregroundStyle(Color.brandMuted)
            .lineLimit(1)
          ViewModePicker()
        }
        Spacer(minLength: 0)
        Text("Ready to copy a card?").font(.brand(42))
        Text("Copy it, check it, then pick the best clips. Your camera card is never changed.")
          .font(.title3)
          .foregroundStyle(Color.brandMuted)
        HStack(spacing: 12) {
          Button("Copy a Card") { NewIngestWindowManager.shared.open(settings: settings, openProject: openProject) }
            .buttonStyle(.brandLarge)
          Button("Open a Project") { if let project = vm.pickProject() { openProject(project) } }
            .buttonStyle(.brandSecondaryLarge)
        }
        Spacer(minLength: 0)
      }
      .foregroundStyle(Color.brandInk)
      .padding(.horizontal, 44)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(Color.brandPale)
  }
}

struct ProjectCard: View {
  let summary: RecentProjectSummary
  let open: () -> Void
  let reveal: () -> Void
  let remove: () -> Void

  var body: some View {
    Button(action: open) {
      VStack(alignment: .leading, spacing: 8) {
        ClipThumbnail(url: coverURL)
          .aspectRatio(16 / 9, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
          .opacity(summary.project == nil ? 0.5 : 1)
        Text(summary.name).font(.system(size: 17, weight: .bold)).lineLimit(1)
        Text(details).foregroundStyle(Color.brandMuted).lineLimit(1)
        if summary.isPartial {
          Label("Not finished. Open it to continue.", systemImage: "exclamationmark.triangle.fill")
            .font(.callout.bold())
            .foregroundStyle(Color.brandWarning)
        } else if summary.clipCount > 0 {
          counts
        }
      }
      .foregroundStyle(Color.brandInk)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu { actions }
    .overlay(alignment: .topTrailing) {
      Menu { actions } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 12, height: 16) }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.brandCompact)
        .fixedSize()
        .help("More actions for \(summary.name)")
        .padding(8)
    }
  }

  @ViewBuilder private var actions: some View {
    Button("Open", action: open)
    Button("Reveal in Finder", action: reveal)
    Button("Remove from Recent", action: remove)
  }

  private var details: String {
    guard summary.project != nil else { return "Not available. Connect its drive to open it." }
    let clips = "\(summary.clipCount) clip\(summary.clipCount == 1 ? "" : "s")"
    let date = summary.createdAt.map { $0.formatted(date: .abbreviated, time: .omitted) }
    return [clips, FileSizeFormatterUtil.string(summary.totalSize), date].compactMap { $0 }.joined(separator: ", ")
  }

  private var counts: some View {
    HStack(spacing: 6) {
      count(summary.kept, .keep)
      count(summary.maybe, .maybe)
      count(summary.rejected, .reject)
      let waiting = summary.clipCount - summary.kept - summary.maybe - summary.rejected
      if waiting > 0 {
        Text("\(waiting) to review").font(.callout.bold()).foregroundStyle(Color.brandText)
      }
    }
  }

  @ViewBuilder private func count(_ value: Int, _ status: CullStatus) -> some View {
    if value > 0 {
      Text("\(value) \(status.label)")
        .font(.callout.bold())
        .foregroundStyle(status.ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(status.fill, in: RoundedRectangle(cornerRadius: BrandRadius.compact, style: .continuous))
    }
  }

  private var coverURL: URL? {
    guard let path = summary.coverThumbnail, !path.isEmpty else { return nil }
    if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
    return summary.projectFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(path) }
  }
}
