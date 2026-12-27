# SlateBox Manual Test Checklist

Use a small test folder with 5–10 short video clips before testing real SD cards.

## Automated coverage

The following mechanics are covered by unit tests in `ClipVaultTests/` and run in CI, so the manual checklist can focus on real-media and permission behavior:

- Streaming copy: byte-identical copies, chunked progress, cancel leaving a resumable partial, resume from a partial, stale-partial discard, never overwriting a destination (`StreamingCopyServiceTests`).
- Verification: fast size check and strong SHA256 pass/fail behavior (`VerificationServiceTests`).
- Source scanning: Sony `PRIVATE/M4ROOT/CLIP` prioritization, proxy exclusion/opt-in, Canon `DCIM` detection, sidecar filtering, recursive generic scans (`SourceScannerTests`).
- Export: copy-only exports, safe `_1`/`_2` duplicate naming, missing-source skips (`ClipExportServiceTests`, `RatingAndSuggestionTests`).
- Project/clip JSON compatibility and rating/status mapping (`ProjectCodableTests`, `ClipCodableTests`, `RatingAndSuggestionTests`).
- Preflight media check: already-imported, same-name-different-size, backup/recent-project, and possible-duplicate classification (`PreflightMediaCheckTests`).
- Physical sorting: folder moves with safe `_1` naming, undo restoring path and folder assignment, and failure leaving clip metadata untouched (`FileMoveServiceTests`).
- Ingest orchestration: end-to-end copy + verify on temp folders, per-clip failure isolation, correct incomplete state, safe names for colliding flat filenames, and cancel leaving a reopenable project with sources untouched (`IngestServiceTests`).
- Recovery helpers: destination-capacity decisions plus actionable disk-full, permission-loss, and unavailable-volume messages (`IngestServiceTests`).
- Diagnostics report content (`DiagnosticsReportServiceTests`).

Still manual only (needs real media, hardware, or relaunch): thumbnail generation from real video, mid-copy pause/resume timing, security-scoped bookmark persistence across relaunch, removable-volume detection, and backup destinations end-to-end.

## Build

- [ ] `make icons` works
- [ ] Xcode opens the project
- [ ] App builds
- [ ] App launches

## Ingest

- [ ] New Ingest opens without clipping
- [ ] Source folder can be selected
- [ ] Sony card structure is detected
- [ ] A card with a `DCIM` folder is detected and named by maker (Canon, Nikon or Camera Card)
- [ ] A detected non-removable source prompts for access at most once
- [ ] Swapping between two granted sources does not re-prompt
- [ ] Swapping back to the first source rescans without a prompt
- [ ] After relaunch, a previously granted non-removable source does not show the picker again
- [ ] Sessions are shown
- [ ] Session selection works
- [ ] Individual clip selection works, if available
- [ ] Destination can be selected
- [ ] Reported destination free space is shown
- [ ] Start Ingest is blocked when known free space is smaller than the selected media
- [ ] A destination whose capacity cannot be read shows an advisory but remains usable
- [ ] Project folder name works
- [ ] Start Ingest enables only when ready

## Partial Ingest

- [ ] Start ingest
- [ ] Cancel after 1–2 files
- [ ] Partial library opens
- [ ] Copied clips appear
- [ ] Pending clips do not crash
- [ ] Resume Ingest works
- [ ] Failed clips are retried by Resume Ingest
- [ ] Canceling a resumed ingest leaves the project labeled Canceled and resumable
- [ ] Disconnecting the destination mid-copy shows a reconnect/resume message and preserves the partial project
- [ ] Filling the destination mid-copy shows an out-of-space/resume message
- [ ] Revoking source or destination access shows a grant-access/resume message

## Views, ratings and assistants

- [ ] Simple / Full switch works in the library and New Ingest, and is remembered after relaunch
- [ ] Switching to Full in a project with many clips feels quick, and the row under the project name has Filter, Sort, Batch, Export, Undo and Settings
- [ ] Full view at the smallest window size: the sidebar, clips and inspector are all fully visible
- [ ] Simple New Ingest: choose a card, untick a session and copy. The result screen appears, and "Choose the Best Clips" opens the project
- [ ] "Copy Another Card" starts with nothing chosen from the last card
- [ ] Stop a Simple copy: the result says it is not finished, and the project can be continued
- [ ] Close the window during a Simple copy: the project opens when the copy ends
- [ ] Buttons: moving the pointer over one changes it, a disabled one is gray but readable, and Tab shows a focus ring (turn on Keyboard navigation in System Settings > Keyboard)
- [ ] Pause turns into Resume and back, in Simple and in Full
- [ ] Settings opened from a project closes with Done and with Esc
- [ ] Home, New Ingest, library and Settings are readable in light and in dark
- [ ] Review: Reject / Maybe / Keep moves to the next unrated clip; space plays and pauses; number keys rate
- [ ] Best Clips: the list makes sense for footage you know, similar takes appear once, and Keep, Keep All, Undo and Not This One work
- [ ] Right panel in Full: problems are listed first, and folded cards stay folded when you select another clip or reopen the app
- [ ] Camera shake: a stand with people walking past is Steady, handheld sway is not, and "Shaky: ..." and "Steadiest: ..." or "Least shaky: ..." in the right panel point at the right places
- [ ] A wide shot of a full room says "Group shot" beside Faces, with no warning
- [ ] Check All Clips checks every clip in the project, not only the selected one, and the right panel counts along. With the drive unplugged it says the files were not found
- [ ] Suggested Ratings: compare with 10-20 clips you know are good, shaky or soft, and note where it is wrong
- [ ] A tripod shot and a smooth pan score as steady; handheld walking does not
- [ ] "Best part" starts playback at the right place
- [ ] Typing in Find and in inspector fields does not lose focus
- [ ] AI and Assistants: the folder has no videos or paths; stills appear only when allowed; a pasted answer is applied only after Accept

## Sound and similar takes

- [ ] A clip with one microphone unplugged says which channel is silent
- [ ] A clip recorded too loud says distorted, with a time that matches
- [ ] A normal clip, and quiet speech that is still usable, raise no warning
- [ ] "Clear sound" off: sound problems are shown but do not change suggested stars
- [ ] An interview with repeated takes is grouped; different scenes are not
- [ ] Keep one take, mark the others, Undo; earlier ratings are never changed
- [ ] "Not a Take" and "These Are Not Takes" still apply after reopening the project

## Copy protection

- [ ] Rate and tag clips while Resume Ingest and Retry Backups run; every change is still there afterwards and after reopening
- [ ] Rate a clip while local analysis is running on it; the rating stays
- [ ] Quit during an ingest shows a warning; Keep Copying continues, Quit Anyway leaves a resumable project
- [ ] The Mac does not idle-sleep during a long copy
- [ ] A backup folder on the source card disables Start Ingest
- [ ] With two library windows open, number keys rate only in the active one, including while its preview is open
- [ ] Full checksum verification is on by default; turning it off in New Ingest also turns it off in Settings
- [ ] Verifying shows progress; canceling during it leaves a project that Resume completes
- [ ] Stop during Resume leaves a resumable project
- [ ] Home returns to all projects; opening another project shows the right clips

## Canon and Nikon cards (needs real cards)

- [ ] Canon card is labelled "Canon Card"; the number of clips matches the camera, for each recording format used
- [ ] Canon RAW (`.CRM`) and MXF clips copy and verify; note whether they preview, with and without Pro Video Formats
- [ ] Nikon card is labelled "Nikon Card"; MOV and MP4 clips copy, play and get a thumbnail
- [ ] Nikon N-RAW or R3D NE copies both the RAW file and its `.MP4` proxy, with matching names after Rename files
- [ ] Shot times are right for both makes
- [ ] A phone or drone card is labelled "Camera Card", not Canon

## Files left on the card

- [ ] A card with photos, audio or RAW video shows an orange "will not be copied" card with correct counts
- [ ] A plain Sony card shows only camera data files and proxies, without a warning
- [ ] An AVCHD card without a Sony `M4ROOT` folder offers its `.MTS` recordings as clips
- [ ] After ingest, the library shows the reminder; Dismiss hides it after reopening too
- [ ] With "Also copy photos, audio and other files" on, they arrive in `Other Files` in their card layout and open correctly
- [ ] Cancel while other files are copying, then Resume; all of them finish
- [ ] A backup folder gets the other files too, and Retry Backups fills in missing ones
- [ ] A card with only photos or audio can be ingested with the option on
- [ ] The free-space check includes the other files
- [ ] The card is unchanged afterwards

## Library

- [ ] Grid is the main workspace
- [ ] Inspector is not too wide
- [ ] Inspector can be hidden/shown
- [ ] Spacebar preview works
- [ ] 5 = 5★ Keep/Favorite
- [ ] 4 = 4★ Keep
- [ ] 3 = 3★ Maybe
- [ ] 2 = 2★ Maybe-Low
- [ ] 1 = 1★ Reject
- [ ] 0 = Unrated
- [ ] Stars on cards and inspector set the rating
- [ ] Setting cull status keeps a consistent rating (Keep does not downgrade 5★)
- [ ] Auto-advance works in preview
- [ ] Next/Previous preview works

## Multi-Select and Batch

- [ ] Command-click adds/removes clips from selection
- [ ] Shift-click selects a range
- [ ] Command-A selects all visible clips
- [ ] Escape clears the multi-selection
- [ ] Selection bar shows the selected count
- [ ] Batch status/rating applies to all selected clips
- [ ] Batch Add Tag / Remove Tag work
- [ ] Batch Edit Metadata sheet applies tags, fields, and flags
- [ ] Apply Suggested Ratings only changes unrated clips

## Persistence

- [ ] Copy a finished project folder to another drive in Finder, open the copy and rate a clip; the original project does not change

- [ ] Close project
- [ ] Reopen project
- [ ] Clip statuses are preserved
- [ ] Metadata is preserved
- [ ] Analysis is preserved
- [ ] Disconnecting the project drive before a metadata edit shows a project-save error banner
- [ ] Reconnect the project drive and use Retry Project Save; the banner clears only after the save succeeds
- [ ] Partial ingest state is preserved

## Export

- [ ] Copy Keeps to Edit Folder copies the right clips
- [ ] Copy Keep + Maybe / 4–5 Star / Selected variants work
- [ ] Export shows progress and a summary, then reveals the folder
- [ ] Export does not overwrite files (duplicates get `_1`, `_2`)
- [ ] Exporting with no matching clips shows an explanation instead of doing nothing
- [ ] Clip Report / Keep List / Reject List CSVs export
- [ ] Verification and Analysis report CSVs export
- [ ] Verification Report CSV shows a `verification method` column (`size check` / `SHA256`) and per-backup status
- [ ] Clip cards read `Verified · size check` with full checksums off and `Verified · SHA256` with them on
- [ ] MHL export (once wired to the UI, #67) writes no entry for a backup that was only size checked
- [ ] Source files are untouched after export

## MHL reports (#67)

- After a **strong** ingest/verify, confirm `Clip.checksum` is persisted (verification CSV / inspector).
- Export MHL (service / follow-up UI): report files land under the project `.clipvault-cache/reports/` (or chosen export folder) - **never** on the source card.
- Fast-only verifies must not produce an MHL success artifact; incomplete/failed clips must not appear as hashed entries.

## Verification throughput (fill in on real media)

Not yet measured. On a Mac with representative 4K60 10-bit media, ingest the same card in **Full checksum verification** off and on and record copy+verify throughput here (chip, source/destination media, file sizes, MB/s for each mode). Do not estimate.

| Date | Mac | Source → destination | Fast (MB/s) | Strong SHA256 (MB/s) |
|---|---|---|---|---|
| | | | | |
