import SwiftUI

struct RootView: View {
  @State private var project: ClipVaultProject?
  /// Changes on every open so the library is rebuilt for the new project.
  @State private var librarySession = UUID()
  @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
  @State private var showOnboarding = false
  @State private var showShortcuts = false

  var body: some View {
    Group {
      if let p = project {
        LibraryView(
          viewModel: LibraryViewModel(project: p),
          openProject: { open($0) },
          goHome: { project = nil }
        )
        .id(librarySession)
      } else {
        HomeView(openProject: { open($0) })
      }
    }
    .frame(minWidth: 1100, minHeight: 720)
    .onAppear {
      if !hasCompletedOnboarding { showOnboarding = true }
    }
    .onReceive(NotificationCenter.default.publisher(for: .showOnboarding)) { _ in
      showOnboarding = true
    }
    .onReceive(NotificationCenter.default.publisher(for: .showKeyboardShortcuts)) { _ in
      showShortcuts = true
    }
    .sheet(isPresented: $showOnboarding) {
      OnboardingView {
        hasCompletedOnboarding = true
        showOnboarding = false
      }
    }
    .sheet(isPresented: $showShortcuts) {
      KeyboardShortcutsView()
    }
  }

  private func open(_ newProject: ClipVaultProject) {
    librarySession = UUID()
    project = newProject
  }
}
