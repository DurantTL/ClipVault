import SwiftUI

// MARK: - Preflight Media Check Views

extension PreflightClipStatus {
  var color: Color {
    switch self {
    case .newMedia: return .brandGood
    case .alreadyInDestination, .alreadyInAnotherProject, .alreadyOnBackup:
      return .brandText
    case .possibleDuplicate: return .brandWarning
    case .sameNameDifferentSize: return .brandDanger
    }
  }

  var systemImage: String {
    switch self {
    case .newMedia: return "sparkles"
    case .alreadyInDestination: return "externaldrive.fill.badge.checkmark"
    case .alreadyInAnotherProject: return "rectangle.stack.badge.checkmark"
    case .alreadyOnBackup: return "archivebox.fill"
    case .possibleDuplicate: return "questionmark.diamond.fill"
    case .sameNameDifferentSize: return "exclamationmark.triangle.fill"
    }
  }
}

struct PreflightSummaryCard: View {
  @ObservedObject var preflight: PreflightMediaCheckViewModel
  let canRun: Bool
  let onRun: () -> Void

  var body: some View {
    CardContainer {
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: 8) {
            Label("Preflight Media Check", systemImage: "checklist.checked")
              .font(.headline)
            if preflight.isRunning {
              ProgressView()
                .controlSize(.small)
            }
          }

          Text(preflight.message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

          HStack(spacing: 8) {
            summaryPill("New", count: preflight.summary.newCount, color: .brandGood)
            summaryPill(
              "Imported",
              count: preflight.summary.alreadyImportedCount,
              color: .brandText
            )
            summaryPill(
              "Review",
              count: preflight.summary.reviewCount,
              color: .brandWarning
            )
          }
          .opacity(preflight.hasResults ? 1 : 0.45)
        }

        Spacer(minLength: 12)

        Button(preflight.hasResults ? "Refresh Preflight" : "Run Preflight") {
          onRun()
        }
        .buttonStyle(.brandCompactPrimary)
        .disabled(!canRun || preflight.isRunning)
      }
      .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
    }
  }

  private func summaryPill(
    _ label: String,
    count: Int,
    color: Color
  ) -> some View {
    Text("\(label) \(count)")
      .font(.caption.bold())
      .padding(.horizontal, 9)
      .padding(.vertical, 4)
      .background(color.opacity(0.13), in: Capsule())
      .foregroundStyle(color)
  }
}

struct PreflightStatusBadge: View {
  let result: PreflightClipResult
  var compact = false

  var body: some View {
    Label(result.status.label, systemImage: result.status.systemImage)
      .font(compact ? .caption2.bold() : .caption.bold())
      .lineLimit(1)
      .padding(.horizontal, compact ? 6 : 8)
      .padding(.vertical, compact ? 3 : 4)
      .background(result.status.color.opacity(0.14), in: Capsule())
      .foregroundStyle(result.status.color)
      .help(helpText)
  }

  private var helpText: String {
    var parts = [result.reason]
    if let location = result.matchedLocationLabel, !location.isEmpty {
      parts.append("Location: \(location)")
    }
    if let path = result.matchedPath, !path.isEmpty {
      parts.append(path)
    }
    return parts.joined(separator: "\n")
  }
}

// MARK: - Files that will not be copied

struct LeftoverFilesCard: View {
  @EnvironmentObject var settings: AppSettings
  @ObservedObject var vm: NewIngestViewModel
  @State private var expanded = false

  /// Long lists are cut off here; the totals always count every file.
  private static let maxRows = 300

  var body: some View {
    CardContainer {
      if vm.isCheckingLeftovers {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Checking the source for files that will not be copied…")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else if let scan = vm.leftovers {
        VStack(alignment: .leading, spacing: 10) {
          let copyable = scan.filesToCopy
          if !copyable.isEmpty {
            Toggle("Also copy photos, audio and other files", isOn: $settings.copyOtherFiles)
              .disabled(vm.isIngesting)
            if settings.copyOtherFiles {
              Label(copyingText(copyable), systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(Color.brandGood)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          content(settings.copyOtherFiles ? scan.withoutCopiedFiles : scan)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  @ViewBuilder private func content(_ scan: LeftoverScan) -> some View {
    // Unselected clips already show in the session list above.
    let summary = LeftoverSummary(scan: scan, unselected: [])
    if summary.groups.isEmpty && summary.isComplete {
      Label("Nothing else on this source will be left behind.", systemImage: "checkmark.circle")
        .font(.caption)
        .foregroundStyle(.secondary)
    } else {
      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(summary.groups) { group in
            Text("\(group.text) — \(FileSizeFormatterUtil.string(group.bytes))")
              .font(.caption)
              .foregroundStyle(group.category.needsAttention ? Color.brandWarning : Color.secondary)
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
              ForEach(rows(scan)) { file in
                HStack {
                  Text(file.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.relativePath)
                  Spacer()
                  Text(FileSizeFormatterUtil.string(file.size))
                    .foregroundStyle(.secondary)
                  Button("Reveal in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                  }
                  .labelStyle(.iconOnly)
                  .buttonStyle(.brandLink)
                }
                .font(.caption)
              }
              if scan.files.count > Self.maxRows {
                Text("…and \(scan.files.count - Self.maxRows) more")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
          .frame(maxHeight: 160)
        }
        .padding(.top, 6)
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Label(
            title(summary, total: scan.files.count),
            systemImage: summary.needsAttention ? "exclamationmark.triangle.fill" : "info.circle"
          )
          .font(.headline)
          .foregroundStyle(summary.needsAttention ? Color.brandWarning : Color.secondary)
          Text(detail(summary))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private func copyingText(_ files: [LeftoverFile]) -> String {
    let size = FileSizeFormatterUtil.string(files.reduce(0) { $0 + $1.size })
    return "\(files.count) file\(files.count == 1 ? "" : "s") (\(size)) will be copied to “\(ExtraFile.folderName)” in the project and verified like clips."
  }

  private func title(_ summary: LeftoverSummary, total: Int) -> String {
    if total == 0 { return "Some of this source could not be read" }
    return "\(total) file\(total == 1 ? "" : "s") will not be copied"
  }

  private func detail(_ summary: LeftoverSummary) -> String {
    summary.message
      ?? "Only \(summary.groups.map(\.text).joined(separator: " and ")), which cameras create alongside each clip."
  }

  /// Files that may matter first, so they are never hidden by the row limit.
  private func rows(_ scan: LeftoverScan) -> [LeftoverFile] {
    let important = scan.files.filter(\.category.needsAttention)
    let routine = scan.files.filter { !$0.category.needsAttention }
    return Array((important + routine).prefix(Self.maxRows))
  }
}
