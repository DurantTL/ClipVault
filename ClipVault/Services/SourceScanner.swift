import Foundation

enum DetectedCardType: String {
  case sony = "Sony Card"
  case canonDCF = "Canon/DCF Card"
  case generic = "Generic Folder"

  var summary: String {
    switch self {
    case .sony: return "Sony card detected: scanning PRIVATE/M4ROOT/CLIP"
    case .canonDCF: return "Canon/DCF card detected: scanning DCIM"
    case .generic: return "Generic folder: recursive scan"
    }
  }
}

final class SourceScanner {
  static let supported = Set(["mov", "mp4", "m4v", "mts", "m2ts", "mxf", "avi", "hevc", "h264", "crm"])
  static let ignoredSidecars = Set(["thm", "jpg", "jpeg", "cr3", "xmp", "xml", "cif", "bin"])
  let security = SecurityScopedBookmarkManager()

  func detectCardType(source: URL) -> DetectedCardType {
    let fm = FileManager.default
    if fm.fileExists(atPath: source.appendingPathComponent("PRIVATE/M4ROOT/CLIP").path) {
      return .sony
    }
    if fm.fileExists(atPath: source.appendingPathComponent("DCIM").path) {
      return .canonDCF
    }
    return .generic
  }

  func scan(source: URL, includeProxyFiles: Bool) throws -> [SourceVideo] {
    try security.withAccess(to: source) {
      let fm = FileManager.default
      let cardType = detectCardType(source: source)
      let sonyClip = source.appendingPathComponent("PRIVATE/M4ROOT/CLIP")
      let sonySub = source.appendingPathComponent("PRIVATE/M4ROOT/SUB")
      let dcim = source.appendingPathComponent("DCIM")
      var roots: [URL] = []
      switch cardType {
      case .sony:
        roots.append(sonyClip)
        if includeProxyFiles && fm.fileExists(atPath: sonySub.path) { roots.append(sonySub) }
      case .canonDCF:
        roots.append(dcim)
      case .generic:
        roots.append(source)
      }
      var out: [SourceVideo] = []
      for root in roots {
        guard
          let e = fm.enumerator(
            at: root, includingPropertiesForKeys: [.isHiddenKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { continue }
        for case let url as URL in e {
          if !includeProxyFiles && url.standardizedFileURL.path.contains("/PRIVATE/M4ROOT/SUB/") {
            continue
          }
          let ext = url.pathExtension.lowercased()
          if Self.ignoredSidecars.contains(ext) { continue }
          guard Self.supported.contains(ext) else { continue }
          let rv = try url.resourceValues(forKeys: [.isHiddenKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey])
          if rv.isHidden == true || url.lastPathComponent.hasPrefix(".") { continue }
          let relBase = source.standardizedFileURL.path
          let rel = url.standardizedFileURL.path.replacingOccurrences(of: relBase + "/", with: "")
          out.append(
            SourceVideo(
              url: url,
              relativePath: rel,
              size: Int64(rv.fileSize ?? 0),
              createdAt: rv.creationDate,
              modifiedAt: rv.contentModificationDate,
              sonyCardFolderPath: cardType == .sony ? sonyClip.path : nil,
              cardType: cardType.rawValue
            ))
        }
      }
      return out.sorted {
        $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
      }
    }
  }
}

// MARK: - Files an ingest leaves behind

/// Why a file on the source is not offered for ingest.
enum LeftoverCategory: String, Codable, CaseIterable, Identifiable, Sendable {
  case notSelected
  case unsupportedVideo
  case videoOutsideScan
  case photo
  case audio
  case other
  case proxy
  case cameraData

  var id: String { rawValue }

  /// Proxies and camera index files are routine; everything else may be footage
  /// or recordings that exist nowhere but on this card.
  var needsAttention: Bool { self != .proxy && self != .cameraData }

  func label(count: Int) -> String {
    let one = count == 1
    switch self {
    case .notSelected: return one ? "clip not selected" : "clips not selected"
    case .unsupportedVideo:
      return one ? "video in a format that is not copied" : "videos in formats that are not copied"
    case .videoOutsideScan:
      return one ? "video in a folder that is not scanned" : "videos in folders that are not scanned"
    case .photo: return one ? "photo" : "photos"
    case .audio: return one ? "audio recording" : "audio recordings"
    case .other: return one ? "other file" : "other files"
    case .proxy: return one ? "proxy video" : "proxy videos"
    case .cameraData: return one ? "camera data file" : "camera data files"
    }
  }
}

struct LeftoverFile: Identifiable, Equatable, Sendable {
  var id: String { relativePath }
  let url: URL
  let relativePath: String
  let size: Int64
  let category: LeftoverCategory
  /// True for a folder that macOS presents as one item; `contents` has its files.
  var isPackage = false
  var contents: [LeftoverFile] = []

  /// The individual files to copy for this entry. Proxies have their own
  /// setting, so they are left out here.
  var filesToCopy: [LeftoverFile] {
    if category == .proxy { return [] }
    return isPackage ? contents : [self]
  }
}

struct LeftoverScan: Equatable, Sendable {
  var files: [LeftoverFile] = []
  /// False when part of the source could not be read, so the list may be short.
  var isComplete = true

  var filesToCopy: [LeftoverFile] { files.flatMap(\.filesToCopy) }

  /// What is still left behind when the other files are copied too.
  var withoutCopiedFiles: LeftoverScan {
    LeftoverScan(files: files.filter(\.filesToCopy.isEmpty), isComplete: isComplete)
  }
}

/// Totals kept in the project, so the warning is still there when someone picks
/// up the card to format it.
struct LeftoverSummary: Codable, Equatable {
  struct Group: Codable, Equatable, Identifiable {
    var category: LeftoverCategory
    var count: Int
    var bytes: Int64
    var id: String { category.rawValue }
    var text: String { "\(count) \(category.label(count: count))" }
  }

  var groups: [Group] = []
  /// False when the source could not be checked completely.
  var isComplete = true
  var isAcknowledged = false

  init(scan: LeftoverScan?, unselected: [SourceVideo]) {
    var totals: [LeftoverCategory: (count: Int, bytes: Int64)] = [:]
    for file in scan?.files ?? [] {
      let total = totals[file.category] ?? (0, 0)
      totals[file.category] = (total.count + 1, total.bytes + file.size)
    }
    if !unselected.isEmpty {
      totals[.notSelected] = (unselected.count, unselected.reduce(0) { $0 + $1.size })
    }
    groups = LeftoverCategory.allCases.compactMap { category in
      totals[category].map { Group(category: category, count: $0.count, bytes: $0.bytes) }
    }
    isComplete = scan?.isComplete ?? false
  }

  var attentionGroups: [Group] { groups.filter(\.category.needsAttention) }
  var needsAttention: Bool { !attentionGroups.isEmpty || !isComplete }

  /// One sentence for banners; nil when there is nothing to warn about.
  var message: String? {
    var parts: [String] = []
    if !attentionGroups.isEmpty {
      parts.append("Not copied from the source: \(attentionGroups.map(\.text).joined(separator: ", ")).")
    }
    if !isComplete { parts.append("The source could not be checked completely for other files.") }
    guard !parts.isEmpty else { return nil }
    return (parts + ["Check these before formatting the card."]).joined(separator: " ")
  }
}

extension SourceScanner {
  private static let photoExtensions = Set([
    "jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff", "dng", "arw", "cr2", "cr3", "nef",
    "nrw", "raf", "orf", "rw2", "pef", "srw", "gpr", "3fr", "iiq",
  ])
  private static let audioExtensions = Set([
    "wav", "bwf", "rf64", "aif", "aiff", "aifc", "caf", "mp3", "m4a", "aac", "flac", "ogg", "wma",
  ])
  private static let unsupportedVideoExtensions = Set([
    "braw", "r3d", "ari", "arx", "nev", "insv", "360", "mkv", "mpg", "mpeg", "m2v", "3gp", "3g2",
    "webm", "wmv", "flv", "vob", "mod", "tod", "ts", "dv",
  ])
  private static let proxyExtensions = Set(["lrv", "lrf"])
  private static let cameraDataExtensions = Set([
    "xml", "xmp", "thm", "cif", "bin", "bdm", "cpi", "mpl", "ctg", "dat", "ind", "bup", "ifo",
    "smi", "ppn", "bim", "db", "log",
  ])

  /// Lists every visible file on the source that `scan` did not return, so
  /// nothing is left behind without being mentioned. Reads names and sizes only.
  func leftovers(source: URL, excluding videos: [SourceVideo]) -> LeftoverScan {
    security.withAccess(to: source) {
      var result = LeftoverScan()
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isPackageKey, .fileSizeKey]
      let root = source.standardizedFileURL.path
      let included = Set(videos.map { $0.url.standardizedFileURL.path })
      var unreadable = false
      guard let enumerator = FileManager.default.enumerator(
        at: source, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, _ in
          unreadable = true
          return true
        })
      else { return LeftoverScan(isComplete: false) }

      for case let url as URL in enumerator {
        if Task.isCancelled {
          result.isComplete = false
          return result
        }
        guard let values = try? url.resourceValues(forKeys: keys) else {
          unreadable = true
          continue
        }
        let path = url.standardizedFileURL.path
        let relative = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
        if values.isPackage == true, values.isRegularFile != true {
          // macOS shows some camera folders (AVCHD) as a single item, and the
          // video scan does not look inside them.
          let package = packageContents(url, relativePath: relative)
          if !package.isComplete { unreadable = true }
          let holdsVideo = package.files.contains {
            $0.category == .videoOutsideScan || $0.category == .unsupportedVideo
          }
          result.files.append(LeftoverFile(
            url: url, relativePath: relative, size: package.files.reduce(0) { $0 + $1.size },
            category: holdsVideo ? .videoOutsideScan : .other,
            isPackage: true, contents: package.files))
          continue
        }
        guard values.isRegularFile == true, !included.contains(path) else { continue }
        result.files.append(LeftoverFile(
          url: url, relativePath: relative, size: Int64(values.fileSize ?? 0),
          category: Self.leftoverCategory(relativePath: relative)))
      }
      result.isComplete = !unreadable
      result.files.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
      return result
    }
  }

  static func leftoverCategory(relativePath: String) -> LeftoverCategory {
    let path = "/" + relativePath.uppercased()
    let ext = (relativePath as NSString).pathExtension.lowercased()
    if path.contains("/M4ROOT/SUB/") || proxyExtensions.contains(ext) { return .proxy }
    // Sony stores a small still for every clip here; they are not photos.
    if path.contains("/M4ROOT/THMBNL/") || cameraDataExtensions.contains(ext) { return .cameraData }
    if supported.contains(ext) { return .videoOutsideScan }
    if unsupportedVideoExtensions.contains(ext) { return .unsupportedVideo }
    if photoExtensions.contains(ext) { return .photo }
    if audioExtensions.contains(ext) { return .audio }
    return .other
  }

  private func packageContents(_ package: URL, relativePath: String) -> LeftoverScan {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    var unreadable = false
    guard let enumerator = FileManager.default.enumerator(
      at: package, includingPropertiesForKeys: Array(keys), options: [],
      errorHandler: { _, _ in
        unreadable = true
        return true
      })
    else { return LeftoverScan(isComplete: false) }
    let root = package.standardizedFileURL.path
    var files: [LeftoverFile] = []
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: keys) else {
        unreadable = true
        continue
      }
      let path = url.standardizedFileURL.path
      guard values.isRegularFile == true, path.hasPrefix(root + "/") else { continue }
      let relative = relativePath + "/" + path.dropFirst(root.count + 1)
      files.append(LeftoverFile(
        url: url, relativePath: relative, size: Int64(values.fileSize ?? 0),
        category: Self.leftoverCategory(relativePath: relative)))
    }
    return LeftoverScan(files: files, isComplete: !unreadable)
  }
}
