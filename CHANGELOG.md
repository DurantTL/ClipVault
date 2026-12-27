# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). Releases are cut by pushing a
`vX.Y.Z` tag, which builds, packages, and publishes a DMG via GitHub Actions.

## [Unreleased]

### Added
- Canon and Nikon cards are recognized by name. Nikon N-RAW and R3D NE files are copied
  as clips with their proxies, and AVCHD recordings are found on other camera cards.
- The right panel lists the steadiest parts of a clip beside the shaky ones. A clip that is
  shaky throughout, or much the same throughout, still gets its worst and best moments.
  Short clips are checked every two seconds from end to end.
- Best Clips: a ranked short list of the best filmed clips, with reasons, one from each
  group of similar takes. Clips you rejected are left out, and nothing is rated until
  you choose.
- A new look on every screen, in light and dark: one teal palette that matches the
  app icon, clearer headings and larger main buttons. "Standard" is a new accent
  color and the default; a color you chose in Settings is kept.
- New home screen with one clear starting point and recent projects as pictures
  with their Keep, Maybe and Reject counts.
- Simple view ends a copy with a result screen that says what was checked, whether
  the backup is finished, and what is still on the card.
- Sound checks: silence, very low level, distortion, and a silent left or right
  channel are shown in the review screen, Suggested Ratings, the inspector and the
  analysis report. Sound only affects suggested ratings if "Clear sound" is on.
- Similar Takes: clips from one camera that look alike and were recorded close
  together are grouped for comparison. Keep the best take and mark the unrated
  others in one step, with undo. Nothing is hidden, and clips can be taken out of a
  group. Clips checked by an earlier version need a new check first.
- Simple and Full views, with a switch in the library and in New Ingest. Simple
  is one question and one button; Full keeps every control. New and existing
  installs open in Simple, and the choice is remembered.
- Review screen with a large player, Reject / Maybe / Keep and a filmstrip. It is
  the Simple library, and a Viewer layout in Full.
- Suggested Ratings: accept, change or skip a suggestion for each unrated clip,
  with the reason and the best part of the clip. "What matters for this project"
  chooses which checks count. Ratings you gave are never changed.
- Find clips by name, tag, person, place, note or status.
- AI and Assistants: share a project's clip list, and stills if you allow it, in a
  folder that Claude Duet for Mac or another AI app can read, then paste its
  answer to review and accept suggestions.
- Pictures are checked on this Mac after an ingest. This can be turned off.
- Option to also copy photos, audio, camera data and other files into an
  `Other Files` folder, verified, backed up and resumed like clips. Off by default.
  A source with no supported video, such as an audio recorder card, can now be
  ingested this way.
- New Ingest lists every visible file on the source that will not be copied, such
  as photos, audio, RED and Blackmagic RAW, and videos in folders that are not
  scanned. The library repeats the totals, including clips left unselected, until
  dismissed, so nothing is forgotten before a card is formatted.

### Changed
- The camera shake check follows the background instead of people, and now finds slow sway,
  tilting and single bumps. It watches three seconds at a time instead of 0.6, looks at more
  places in long clips, and names the parts that shake. Clips checked before need checking again.
- Every button uses one design in three sizes, with a clear outline, a response to the
  pointer, and a readable label when it is disabled. Corners, stars and status colors
  match across screens, and Settings uses the same cards and tabs as the rest of the app.
- Pause and Resume are one button, media checks start from one place instead of three,
  and the selection buttons in Full New Ingest wrap instead of running off the edge.
- The inspector shows the check results right under the rating, in plain words with
  problems first. The numbers are under Measurements, and every card can be folded.
- Switching between Simple and Full is faster. The toolbar now has the same buttons in
  both views, and Filter, Sort, thumbnail size, Batch, Export, Undo, Settings and the
  other Full controls are in a row under the project name.
- Full view fits the smallest library window. The sidebar and inspector were cut
  off at the edges, and the keyboard hints wrapped onto four lines.
- The home screen says what the Simple / Full switch changes.
- Focus and shake are measured properly. Shake now comes from movement between
  consecutive frames; it used to compare brightness between frames seconds apart.
  Focus is measured at or near full resolution instead of on small pictures.
  Several parts of each clip are checked, and a shoot that is dark on purpose is
  no longer marked down. Clips checked by an earlier version should be analyzed
  again.
- Typing in a library text field no longer loses focus when the view updates.
- Full checksum verification (SHA256) is now the default for ingest, backups and
  edit-folder exports, with a checkbox in New Ingest and Settings to turn it off.
  A mode you chose earlier is kept.
- Files are hashed while they are copied, so the card is read only once. The
  finished copy is read back from the drive rather than from memory where macOS
  allows it, and backups are compared with the card's checksum.
- Verification shows progress and can be canceled.

### Added
- Library and inspector show per-destination status: clip cards with backups
  show "n/m copies verified", the inspector lists each destination with its
  verification method (size check vs SHA256), and a "Retry Backups" banner
  repairs finished projects that are missing a verified backup.
- Resume now copies only the backup destinations that are missing or failed
  for clips with a verified primary, never re-copying a verified destination,
  and clears a stale backup warning once the backup verifies. Also available
  as `IngestService.retryBackups` for finished projects (UI to follow).
- Per-destination copy/verify records on every clip (primary, Backup 1,
  Backup 2) with verification method, checksum, size, timestamp and error.
  A backup failure never masks a verified primary, and a size-checked copy is
  never labeled checksum-verified. Old projects derive the primary record from
  their existing fields without data loss. (UI and resume-retry follow.)
- Destination-capacity preflight with blocking for known insufficient space,
  low-space warnings, and a non-blocking advisory when a NAS cannot report capacity.
- Actionable recovery messages for disk-full, disconnected-volume,
  permission-loss, and read-only failures during ingest, resume, backup,
  project save, and report export.
- Preflight Media Check before ingest: source clips are compared by file
  identity against the destination, configured backups, and recent projects,
  with per-clip statuses and skip-already-copied selection.
- First-launch onboarding walkthrough (drives → protected copy → project
  library → cull → export), re-openable from Help → Welcome.
- Keyboard shortcut cheat sheet under Help → Keyboard Shortcuts.
- Help → Save Diagnostics Report… writes a local plain-text support report
  (app/system/settings/recent projects). Nothing is uploaded.
- Tag-triggered release workflow: Release build, optional Developer ID
  signing and notarization when secrets are configured, DMG packaging, and a
  published GitHub Release.

### Fixed
- Movies outside `DCIM` were missed on cards that also had a `DCIM` folder, such as Canon
  `XFVC`, `CRM` and `CONTENTS`. The whole card is scanned now.
- Phones, drones and other cameras are no longer tagged as Canon.
- A project folder that was copied elsewhere saved its changes into the original project.
- Transfer reports (MHL) listed the old location of clips moved in the library.
- Small faces in wide and crowd shots are no longer marked as a problem. The right panel
  says "Group shot" or "Small, wide shot", and the tag is now Small Faces.
- Check All Clips only checked the selected clip. It now checks the whole project.
- Clips checked by an older version no longer show their old shake result as if it were
  current. The right panel says so, shows progress while checking, and reports files it
  cannot find. A clip with steady and shaky parts is no longer just called Steady.
- Settings opened from a project has a Done button and closes with Esc. There was no
  way out of it before.
- Ratings, tags and notes changed during Resume, Retry Backups or local analysis
  are no longer overwritten when that work finishes.
- Preflight keeps clips selected when they reuse a filename but have a different
  size (cameras restart numbering after a format), and New Ingest warns when
  possible duplicates will not be copied.
- A copy that fails verification is set aside as `<name>.unverified`, and Resume
  copies the clip again instead of failing on the same bad file forever.
- Start Ingest cannot be started twice for the same card.
- A backup folder on the source card is refused. Missing backup folders, low
  backup space and backups on the same drive as another copy are called out.
- Keyboard rating and navigation commands only affect the active window.
- The Mac stays awake while copying, and quitting during a copy asks first.
- Undo Last Move restores every clip from a batch move.
- Resumed clips get duration, resolution and codec, and clips record their ingest
  date, so Ingest Order sorting works.
- Ingest progress shows the current file and the total separately; Resume and
  Retry Backups show progress and can be stopped.
- The library has a Home button, and a new ingest opens as its own library.
- Unsigned-build instructions match macOS 15.
- Edit-folder exports now use the same streaming copy as ingest and verify each
  copy (using the Verification mode from Settings) before it counts. A copy that
  fails verification is kept as `<name>.unverified` so an editor never imports
  it as good media, canceled or failed exports leave no partial files, and the
  summary says which method verified the copies.
- MHL export no longer falls back to a bare filename when a clip's path inside
  the destination can't be determined; it stops with a clear error instead, and
  rejects absolute or `..` paths. Removed a stray probe file from the repo root.
- The privacy page and README now document the one network request (manual
  Check for Updates) and the sandbox entitlements, including `network.client`.
- New Ingest refuses a destination that is inside the source folder, or on the
  same card/removable volume as a detected camera card, with a visible message
  and a disabled Start button; the ingest service refuses it too. Nothing is
  ever written onto the source.
- A backup warning on a clip is no longer overwritten by the "preview
  unavailable" message when metadata reading fails.
- Thumbnail generation asserts its storage directory stays inside the granted
  access root; containment comparison now treats composed/decomposed Unicode
  names as equal, with tests for case-insensitive and Unicode paths.
- Added `LibraryViewModel` unit tests covering filters, sorting, rating/cull
  sync, multi-select edits, persistence, and edit-folder export scopes.
- Destination containment is now asserted for backups, resume, alias folders,
  physical-sort moves, edit-folder exports, and MHL report output, not only
  the primary ingest folder.
- Project and shoot names are validated (no `..`, separators, `~`, control
  characters) and ingest asserts the project folder stays inside the chosen
  destination; Start Ingest is blocked with a clear message otherwise.
- Recent project rows now have a stable, path-based identity.
- `PlayerViewModel` is `@MainActor`; preview debug logging is off by default
  (`defaults write <bundle id> previewDebugLogging -bool YES` to enable).

### Security
- Moving and resuming only touch files inside the project and the source, whatever a
  project file says.
- Spreadsheet reports cannot carry formulas from file names or notes. The exported project
  data no longer includes saved folder permissions, and system logs hide file names.
- Check for Updates only opens secure GitHub pages.

### Changed
- Verification stays on the fast size check by default, but the guarantee is now
  explicit everywhere: clip cards read "Verified · size check" or
  "Verified · SHA256", the Verification Report CSV gains method and per-backup
  columns, and MHL export lists a destination only for clips whose copy there
  was verified with SHA256.
- All user-visible brand strings flow through `AppBrand`; hidden on-disk
  format identifiers are frozen regardless of future product renames.
- Settings toggles without an implementation are hidden until their features
  exist.
- `README.md` restructured from accreted release notes into a reference
  document: duplicated sections merged, dated "polish pass" / "workflow
  update" / "recent improvements" headings removed, the five separate
  "Known limitations" lists consolidated into one, and unimplemented
  capabilities linked to their tracking issues.
- `ROADMAP.md` reordered around the trust layer and the safe-release wedge.
  Adds Phase 3 (menu-bar card status and physical card lifecycle), a Portable
  Core and Archive phase, audio and consistency analysis, and the three
  remaining Phase 0 trust gates: destination-path containment, independent
  per-destination state, and the full-content verification default.

### Fixed (documentation)
- Corrected contradictory keyboard-shortcut documentation. The README listed
  two different mappings; the accurate one matches `ClipVaultApp.swift`
  (5 = Favorite/Best Keep, 4 = Keep, 3 = Maybe, 2 = Maybe-Low, 1 = Reject,
  0 = Unrated).
- Resolved a conflict between the roadmap and the product plan over
  transcription. It is a local, on-device capability, not an opt-in cloud
  feature.
- Documented that `MHLReportService` is implemented and tested but not yet
  reachable from the UI, rather than implying MHL export ships today.

### Fixed
- Failed ingests now keep `ingestIncomplete` set, and canceling a resumed
  ingest preserves the Canceled/resumable project state instead of overwriting
  it as a generic incomplete result.
- Project-save, report-export, and undo failures are no longer silently
  discarded; the library presents an error banner and allows failed project
  saves to be retried.
- Backup destinations now resolve through their persisted security-scoped
  bookmarks, backup failures no longer cancel later backup attempts, and a
  cancel during backup correctly cancels the ingest.
- App no longer hangs on launch when a configured folder or recent project
  lives on a disconnected network drive or external volume. Security-scoped
  bookmarks now resolve without mounting (and off the main thread at launch),
  so unavailable volumes are skipped and re-resolved on demand instead of
  stalling startup.
- Stale security-scoped bookmarks now self-heal. When a file server or volume
  is renamed, resolving its bookmark reports it stale; project-folder and
  storage/backup bookmarks are now re-created from the resolved location and
  persisted, so a renamed server keeps opening instead of failing every launch.
- Documentation now matches the real on-disk file names
  (`.clipvault-project.json`, `.clipvault-cache`, `.clipvault-partial`).

## Pre-release history

Before the changelog was introduced, development shipped: guided ingest with
Sony/Canon/generic card detection, streaming chunked copy with pause/resume
and reopenable partial ingests, fast and SHA256 verification, backup
destinations, library culling with 0–5 star ratings and keyboard review,
multi-select and bulk metadata, local rule-based and Vision analysis with
suggested ratings, aliases, edit-folder export with safe duplicate naming,
CSV/JSON reports, editor handoff (Finder, DaVinci Resolve, Final Cut Pro),
camera/card metadata, Apple Silicon performance profiles, and automated
safety-pipeline tests.
