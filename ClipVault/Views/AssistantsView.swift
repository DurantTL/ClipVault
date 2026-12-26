import AppKit
import SwiftUI

/// What runs on this Mac, and how to share a project with an outside AI app.
struct AssistantsView: View {
  @ObservedObject var vm: LibraryViewModel
  @Environment(\.dismiss) private var dismiss
  @AppStorage("checkPicturesAfterIngest") private var checkAfterIngest = true
  @AppStorage("assistantIncludesStills") private var includesStills = false
  @State private var answer = ""
  @State private var suggestions: [AssistantSuggestion] = []
  @State private var message: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("AI and assistants").font(.brand(28))
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(18)
      Divider()
      HStack(alignment: .top, spacing: 0) {
        onThisMac
        outside
      }
    }
    .frame(minWidth: 940, idealWidth: 1020, minHeight: 600, idealHeight: 680)
    .buttonStyle(.brandSecondary)
    .background(Color.brandPage)
  }

  private var onThisMac: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("On this Mac").font(.brand(28))
      Text("These checks never send your footage anywhere and work without the internet.")
        .foregroundStyle(.secondary)
      Toggle(isOn: $checkAfterIngest) {
        VStack(alignment: .leading) {
          Text("Check clips after each ingest").bold()
          Text("Focus, shake, light, faces and sound, and which takes look alike").foregroundStyle(.secondary)
        }
      }
      Text("Suggestions wait for you. A rating you gave is never changed.")
        .foregroundStyle(.secondary)
      Spacer()
    }
    .toggleStyle(.checkbox)
    .padding(24)
    .frame(width: 380, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
  }

  private var outside: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Outside AI apps").font(.brand(28))
        Text("Claude Duet for Mac can read a folder you share with it. \(AppBrand.appName) writes your clip list there. Other AI apps can use the same folder if you give them its files.")
          .foregroundStyle(.secondary)

        CardContainer {
          VStack(alignment: .leading, spacing: 10) {
            Text("1. Share this project").font(.headline)
            Toggle("Include one still picture per clip", isOn: $includesStills)
              .toggleStyle(.checkbox)
            Text("Shares clip names, ratings, tags, notes and picture checks. Videos and folder locations are not shared. Whatever an AI app reads is sent to the company that runs it, and stills may show faces.")
              .font(.callout)
              .foregroundStyle(.secondary)
            Button("Create or Update Folder…") { share() }
              .buttonStyle(.brand)
            Text("In Claude Duet, add that folder in Settings > This Mac, then ask it to read “Read me first” and suggest ratings.")
              .font(.callout)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        CardContainer {
          VStack(alignment: .leading, spacing: 10) {
            Text("2. Paste its answer").font(.headline)
            TextEditor(text: $answer)
              .font(.body.monospaced())
              .frame(height: 90)
              .overlay(RoundedRectangle(cornerRadius: BrandRadius.compact, style: .continuous).strokeBorder(Color.brandEdge))
              .accessibilityLabel("Answer from the AI app")
            Button("Read Suggestions") { read() }
              .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ForEach(suggestions) { suggestionRow($0) }
            if suggestions.count > 1 {
              Button("Accept All \(suggestions.count)") {
                vm.accept(suggestions)
                message = "\(suggestions.count) suggestions accepted."
                suggestions = []
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let message { Text(message).bold() }
        Text("An AI app can only suggest. It cannot copy, move, rename or delete files through \(AppBrand.appName), or touch a camera card.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Color.brandPale)
  }

  private func suggestionRow(_ suggestion: AssistantSuggestion) -> some View {
    let current = vm.project.clips.first { $0.id == suggestion.clipID }
    return HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(suggestion.clipName).bold()
        if let stars = suggestion.stars {
          Text((current?.rating ?? 0) > 0 ? "Change your \(current?.rating ?? 0)★ to \(stars)★" : "Rate \(stars)★")
        }
        if !suggestion.tags.isEmpty { Text("Add tags: \(suggestion.tags.joined(separator: ", "))") }
        if !suggestion.reason.isEmpty { Text(suggestion.reason).foregroundStyle(.secondary) }
      }
      Spacer()
      Button("Accept") {
        vm.accept([suggestion])
        suggestions.removeAll { $0.id == suggestion.id }
      }
      .buttonStyle(.brandCompactPrimary)
      Button("Decline") { suggestions.removeAll { $0.id == suggestion.id } }
        .buttonStyle(.brandCompact)
    }
    .padding(.vertical, 4)
  }

  private func read() {
    suggestions = AssistantSuggestion.parse(answer, clips: vm.project.clips)
    message = suggestions.isEmpty
      ? "No suggestions found. Each line should look like: C0001.MP4 | 4 | Tag | Reason" : nil
  }

  private func share() {
    let panel = NSOpenPanel()
    panel.message = "Choose where to put the shared folder. Do not choose a camera card."
    panel.prompt = "Share Here"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    if let source = vm.project.clips.first?.sourceRootURL,
      SourceDestinationGuard.conflict(
        source: source, destination: folder,
        sourceLooksLikeCard: SourceScanner().detectCardType(source: source) != .generic) != nil {
      message = "That folder is on the source card. Choose a folder on your Mac."
      return
    }
    do {
      let target = try AssistantFolderService().write(
        project: vm.project, to: folder, includeStills: includesStills,
        stillURL: { vm.existingThumbnailURL(for: $0) })
      message = "Shared in \(target.path)"
      NSWorkspace.shared.activateFileViewerSelecting([target])
    } catch {
      message = StorageRecovery.message(for: error, operation: .export)
    }
  }
}
