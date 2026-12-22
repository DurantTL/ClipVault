import Foundation

struct ClipVaultProject: Identifiable, Codable {
  static let currentSchemaVersion = 1

  var schemaVersion: Int = Self.currentSchemaVersion
  var id = UUID()
  var name: String
  var createdAt = Date()
  var lastOpenedAt: Date?
  var sourceBookmarkData: Data?
  var destinationBookmarkData: Data?
  var projectFolderBookmarkData: Data?
  var projectFolderPath: String
  var ingestIncomplete: Bool = false
  var ingestStatus: ProjectIngestStatus = .notStarted
  var totalSelectedClips: Int = 0
  var copiedClipCount: Int = 0
  var verifiedClipCount: Int = 0
  var failedClipCount: Int = 0
  var pendingClipCount: Int = 0
  var lastIngestDate: Date?
  var canResumeIngest: Bool = false
  var sourceSessions: [IngestSession] = []
  var selectedSessionIDs: [UUID] = []
  var customFolders: [String] = ["Sermon", "B-Roll", "Social Media", "Archive", "Review Later"]
  var clips: [Clip] = []

  var projectTitle: String = ""
  var productionName: String = ""
  var clientOrOrganization: String = ""
  var eventName: String = ""
  var eventDate: Date?
  var location: String = ""
  var cameraOperator: String = ""
  var cameraModel: String = ""
  var notes: String = ""
  var defaultTags: [String] = []
  var ingestCameraCardMetadata: IngestCameraCardMetadata?
  /// What the ingest did not copy from its source. Nil for projects made before
  /// this was recorded, which must not be read as "nothing was left behind".
  var leftovers: LeftoverSummary?
  /// Photos, audio and other files copied along with the clips. They are kept
  /// apart from `clips` because they are not culled or previewed.
  var extraFiles: [ExtraFile] = []
  /// What rating suggestions look for in this project; nil means everything.
  var ratingPriorities: RatingPriorities?
  /// Clips the user took out of similar-take groups.
  var separatedClipIDs: [UUID] = []

  init(
    id: UUID = UUID(),
    name: String,
    createdAt: Date = Date(),
    lastOpenedAt: Date? = nil,
    sourceBookmarkData: Data? = nil,
    destinationBookmarkData: Data? = nil,
    projectFolderBookmarkData: Data? = nil,
    projectFolderPath: String,
    ingestIncomplete: Bool = false,
    ingestStatus: ProjectIngestStatus = .notStarted,
    totalSelectedClips: Int = 0,
    copiedClipCount: Int = 0,
    verifiedClipCount: Int = 0,
    failedClipCount: Int = 0,
    pendingClipCount: Int = 0,
    lastIngestDate: Date? = nil,
    canResumeIngest: Bool = false,
    sourceSessions: [IngestSession] = [],
    selectedSessionIDs: [UUID] = [],
    customFolders: [String] = ["Sermon", "B-Roll", "Social Media", "Archive", "Review Later"],
    clips: [Clip] = []
  ) {
    self.schemaVersion = Self.currentSchemaVersion
    self.id = id
    self.name = name
    self.createdAt = createdAt
    self.lastOpenedAt = lastOpenedAt
    self.sourceBookmarkData = sourceBookmarkData
    self.destinationBookmarkData = destinationBookmarkData
    self.projectFolderBookmarkData = projectFolderBookmarkData
    self.projectFolderPath = projectFolderPath
    self.ingestIncomplete = ingestIncomplete
    self.ingestStatus = ingestStatus
    self.totalSelectedClips = totalSelectedClips
    self.copiedClipCount = copiedClipCount
    self.verifiedClipCount = verifiedClipCount
    self.failedClipCount = failedClipCount
    self.pendingClipCount = pendingClipCount
    self.lastIngestDate = lastIngestDate
    self.canResumeIngest = canResumeIngest
    self.sourceSessions = sourceSessions
    self.selectedSessionIDs = selectedSessionIDs
    self.customFolders = customFolders
    self.clips = clips
  }

  enum CodingKeys: String, CodingKey {
    case schemaVersion, id, name, createdAt, lastOpenedAt, sourceBookmarkData, destinationBookmarkData
    case projectFolderBookmarkData, projectFolderPath, ingestIncomplete, ingestStatus
    case totalSelectedClips, copiedClipCount, verifiedClipCount, failedClipCount, pendingClipCount
    case lastIngestDate, canResumeIngest, sourceSessions, selectedSessionIDs, customFolders, clips
    case projectTitle, productionName, clientOrOrganization, eventName, eventDate, location
    case cameraOperator, cameraModel, notes, defaultTags, ingestCameraCardMetadata, leftovers, extraFiles, ratingPriorities, separatedClipIDs
    case isComplete, complete, isInProgress, wasCanceled
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
    id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    name = try c.decode(String.self, forKey: .name)
    createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
    sourceBookmarkData = try c.decodeIfPresent(Data.self, forKey: .sourceBookmarkData)
    destinationBookmarkData = try c.decodeIfPresent(Data.self, forKey: .destinationBookmarkData)
    projectFolderBookmarkData = try c.decodeIfPresent(Data.self, forKey: .projectFolderBookmarkData)
    projectFolderPath = try c.decode(String.self, forKey: .projectFolderPath)
    ingestIncomplete = try c.decodeIfPresent(Bool.self, forKey: .ingestIncomplete) ?? false
    clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
    let decodedIngestStatus = try? c.decodeIfPresent(
      ProjectIngestStatus.self,
      forKey: .ingestStatus
    )
    let legacyIsComplete = try c.decodeIfPresent(Bool.self, forKey: .isComplete)
    let legacyComplete = try c.decodeIfPresent(Bool.self, forKey: .complete)
    let legacyIsInProgress = try c.decodeIfPresent(Bool.self, forKey: .isInProgress)
    let legacyWasCanceled = try c.decodeIfPresent(Bool.self, forKey: .wasCanceled)
    let legacyCanResumeIngest = try c.decodeIfPresent(Bool.self, forKey: .canResumeIngest)
    let inferredStatus = Self.inferIngestStatus(
      from: clips,
      ingestIncomplete: ingestIncomplete
    )

    if let decodedIngestStatus {
      ingestStatus = decodedIngestStatus
    } else if legacyWasCanceled == true {
      ingestStatus = .canceled
    } else if legacyIsInProgress == true {
      ingestStatus = .inProgress
    } else if legacyIsComplete == true || legacyComplete == true {
      ingestStatus = .complete
    } else if legacyCanResumeIngest == true || ingestIncomplete {
      ingestStatus = .incomplete
    } else {
      ingestStatus = inferredStatus
    }
    totalSelectedClips = try c.decodeIfPresent(Int.self, forKey: .totalSelectedClips) ?? clips.count
    copiedClipCount = try c.decodeIfPresent(Int.self, forKey: .copiedClipCount) ?? clips.filter { $0.copyStatus == .copied || $0.verificationStatus == .verified }.count
    verifiedClipCount = try c.decodeIfPresent(Int.self, forKey: .verifiedClipCount) ?? clips.filter { $0.verificationStatus == .verified }.count
    failedClipCount = try c.decodeIfPresent(Int.self, forKey: .failedClipCount) ?? clips.filter { $0.copyStatus == .failed || $0.verificationStatus == .failed }.count
    pendingClipCount = try c.decodeIfPresent(Int.self, forKey: .pendingClipCount) ?? max(0, totalSelectedClips - copiedClipCount - failedClipCount)
    lastIngestDate = try c.decodeIfPresent(Date.self, forKey: .lastIngestDate)
    canResumeIngest = legacyCanResumeIngest ?? ingestStatus.canResume
    sourceSessions = try c.decodeIfPresent([IngestSession].self, forKey: .sourceSessions) ?? []
    selectedSessionIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedSessionIDs) ?? []
    customFolders = try c.decodeIfPresent([String].self, forKey: .customFolders) ?? ["Sermon", "B-Roll", "Social Media", "Archive", "Review Later"]
    projectTitle = try c.decodeIfPresent(String.self, forKey: .projectTitle) ?? ""
    productionName = try c.decodeIfPresent(String.self, forKey: .productionName) ?? ""
    clientOrOrganization = try c.decodeIfPresent(String.self, forKey: .clientOrOrganization) ?? ""
    eventName = try c.decodeIfPresent(String.self, forKey: .eventName) ?? ""
    eventDate = try c.decodeIfPresent(Date.self, forKey: .eventDate)
    location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
    cameraOperator = try c.decodeIfPresent(String.self, forKey: .cameraOperator) ?? ""
    cameraModel = try c.decodeIfPresent(String.self, forKey: .cameraModel) ?? ""
    notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    defaultTags = try c.decodeIfPresent([String].self, forKey: .defaultTags) ?? []
    ingestCameraCardMetadata = try c.decodeIfPresent(IngestCameraCardMetadata.self, forKey: .ingestCameraCardMetadata)
    // Informational only, so an unreadable value never blocks opening a project.
    leftovers = (try? c.decodeIfPresent(LeftoverSummary.self, forKey: .leftovers)) ?? nil
    extraFiles = try c.decodeIfPresent([ExtraFile].self, forKey: .extraFiles) ?? []
    ratingPriorities = try c.decodeIfPresent(RatingPriorities.self, forKey: .ratingPriorities)
    separatedClipIDs = try c.decodeIfPresent([UUID].self, forKey: .separatedClipIDs) ?? []
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encodeIfPresent(lastOpenedAt, forKey: .lastOpenedAt)
    try container.encodeIfPresent(sourceBookmarkData, forKey: .sourceBookmarkData)
    try container.encodeIfPresent(destinationBookmarkData, forKey: .destinationBookmarkData)
    try container.encodeIfPresent(projectFolderBookmarkData, forKey: .projectFolderBookmarkData)
    try container.encode(projectFolderPath, forKey: .projectFolderPath)
    try container.encode(ingestIncomplete, forKey: .ingestIncomplete)
    try container.encode(ingestStatus, forKey: .ingestStatus)
    try container.encode(totalSelectedClips, forKey: .totalSelectedClips)
    try container.encode(copiedClipCount, forKey: .copiedClipCount)
    try container.encode(verifiedClipCount, forKey: .verifiedClipCount)
    try container.encode(failedClipCount, forKey: .failedClipCount)
    try container.encode(pendingClipCount, forKey: .pendingClipCount)
    try container.encodeIfPresent(lastIngestDate, forKey: .lastIngestDate)
    try container.encode(canResumeIngest, forKey: .canResumeIngest)
    try container.encode(sourceSessions, forKey: .sourceSessions)
    try container.encode(selectedSessionIDs, forKey: .selectedSessionIDs)
    try container.encode(customFolders, forKey: .customFolders)
    try container.encode(clips, forKey: .clips)
    try container.encode(projectTitle, forKey: .projectTitle)
    try container.encode(productionName, forKey: .productionName)
    try container.encode(clientOrOrganization, forKey: .clientOrOrganization)
    try container.encode(eventName, forKey: .eventName)
    try container.encodeIfPresent(eventDate, forKey: .eventDate)
    try container.encode(location, forKey: .location)
    try container.encode(cameraOperator, forKey: .cameraOperator)
    try container.encode(cameraModel, forKey: .cameraModel)
    try container.encode(notes, forKey: .notes)
    try container.encode(defaultTags, forKey: .defaultTags)
    try container.encodeIfPresent(ingestCameraCardMetadata, forKey: .ingestCameraCardMetadata)
    try container.encodeIfPresent(leftovers, forKey: .leftovers)
    try container.encodeIfPresent(ratingPriorities, forKey: .ratingPriorities)
    if !separatedClipIDs.isEmpty { try container.encode(separatedClipIDs, forKey: .separatedClipIDs) }
    if !extraFiles.isEmpty { try container.encode(extraFiles, forKey: .extraFiles) }
  }

  private static func inferIngestStatus(
    from clips: [Clip],
    ingestIncomplete: Bool
  ) -> ProjectIngestStatus {
    guard !clips.isEmpty else {
      return ingestIncomplete ? .incomplete : .notStarted
    }

    if clips.allSatisfy({ $0.verificationStatus == .verified }) {
      return .complete
    }

    let copiedOrVerifiedClipCount = clips.filter {
      $0.copyStatus == .copied || $0.verificationStatus == .copied || $0.verificationStatus == .verified
    }.count

    if copiedOrVerifiedClipCount > 0 || ingestIncomplete {
      return .incomplete
    }

    return .notStarted
  }
}

extension ClipVaultProject {
  /// Applies a checkpoint from a running resume or backup retry. Only clips the
  /// copy changed since `base` are touched, and only their ingest-owned fields.
  mutating func adoptIngestProgress(from snapshot: ClipVaultProject, since base: ClipVaultProject) {
    ingestStatus = snapshot.ingestStatus
    ingestIncomplete = snapshot.ingestIncomplete
    canResumeIngest = snapshot.canResumeIngest
    totalSelectedClips = snapshot.totalSelectedClips
    copiedClipCount = snapshot.copiedClipCount
    verifiedClipCount = snapshot.verifiedClipCount
    failedClipCount = snapshot.failedClipCount
    pendingClipCount = snapshot.pendingClipCount
    lastIngestDate = snapshot.lastIngestDate
    extraFiles = snapshot.extraFiles
    let before = Dictionary(base.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let after = Dictionary(snapshot.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for index in clips.indices {
      guard let updated = after[clips[index].id], updated != before[updated.id] else { continue }
      clips[index].adoptIngestState(from: updated)
    }
  }
}

/// A file that is not a clip, copied and verified the same way.
struct ExtraFile: Codable, Equatable, Identifiable {
  /// Folder inside the project that holds these files, in their card layout.
  static let folderName = "Other Files"

  var id = UUID()
  var sourceRelativePath: String
  /// Path inside the project folder.
  var relativePath: String
  var size: Int64
  var records: [DestinationCopyRecord] = []

  init(sourceRelativePath: String, size: Int64) {
    self.sourceRelativePath = sourceRelativePath
    self.relativePath = Self.folderName + "/" + sourceRelativePath
    self.size = size
  }

  var isVerified: Bool { record(for: .primary)?.isVerified == true }

  func record(for role: DestinationRole) -> DestinationCopyRecord? {
    records.first { $0.role == role }
  }

  mutating func setRecord(_ record: DestinationCopyRecord) {
    if let index = records.firstIndex(where: { $0.role == record.role }) {
      records[index] = record
    } else {
      records.append(record)
    }
  }

  /// Clip-shaped view of this file, only for the verification report.
  func reportRow(projectFolder: String) -> Clip {
    let name = (relativePath as NSString).lastPathComponent
    var row = Clip(
      originalSourcePath: sourceRelativePath,
      originalFilename: (sourceRelativePath as NSString).lastPathComponent,
      currentPath: (projectFolder as NSString).appendingPathComponent(relativePath),
      currentFilename: name, relativePath: relativePath, fileSize: size)
    let primary = record(for: .primary)
    row.copyStatus = primary?.copyState ?? .pending
    row.verificationStatus = primary?.verificationState ?? .pending
    row.checksum = primary?.checksum
    row.errorMessage = records.compactMap(\.errorMessage).first
    row.destinationRecords = records
    return row
  }
}

extension ClipVaultProject {
  var unverifiedExtraFiles: [ExtraFile] { extraFiles.filter { !$0.isVerified } }

  func extraFilesMissingBackups(configured: Set<DestinationRole>) -> Int {
    extraFiles.filter { file in
      file.isVerified && configured.contains { file.record(for: $0)?.isVerified != true }
    }.count
  }
}
