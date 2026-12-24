import CryptoKit
import Foundation

/// Keeps each draft in one file. A save writes a temporary file, waits until its bytes come before
/// everything that follows on the disk, and then takes the place of the old file. So a reader sees the
/// old text or the new text, never a mix.
///
/// Give each account its own folder, and give the folder to nothing else.
public struct FileDraftStorage: DraftPersistence {
  private let folder: DraftFolder

  /// The folder is created with the first save. `protection` and `excludedFromBackup` apply to every
  /// file that this storage writes, and to the folder if the storage creates it.
  public init(
    directory: URL, protection: FileProtectionType? = .completeUntilFirstUserAuthentication,
    excludedFromBackup: Bool = true
  ) {
    folder = DraftFolder(
      directory: directory, protection: protection, excludedFromBackup: excludedFromBackup)
  }

  /// Throws if a file cannot be read, for example before the first unlock of the device.
  public func load() async throws -> DraftArchive { try await folder.load() }
  public func save(_ record: DraftRecord) async throws { try await folder.save(record) }
  public func remove(destinationID: String, key: String) async throws {
    try await folder.remove(DraftID(destinationID: destinationID, key: key))
  }
  /// Also removes damaged files. Files of a newer version and files of others stay.
  public func removeAll() async throws { try await folder.removeAll() }
}

enum DraftFileError: Error, Equatable, LocalizedError {
  case newerVersion

  var errorDescription: String? {
    "A newer version of the app wrote this draft. Update the app to change it."
  }
}

/// The file format, without any file access.
///
/// One header line `{"bytes":N,"format":"webshell-draft","sha256":"…","version":1}`, a line feed,
/// then N bytes: the record as JSON with sorted keys and an ISO 8601 date with milliseconds.
enum DraftFile {
  enum Content: Equatable { case record(DraftRecord), newer, damaged }

  static let format = "webshell-draft"
  static let version = 1
  static let maxHeaderBytes = 1_024
  /// 1 MiB of text can grow 6 times in JSON.
  static let maxBytes = 7 * 1_048_576

  private struct Header: Codable {
    let bytes: Int
    let format: String
    let sha256: String
    let version: Int
  }

  /// A newer version may change every field except these two.
  private struct Marker: Decodable {
    let format: String
    let version: Int
  }

  /// The zero byte ends the tab. Two different drafts could have one file if the tab is empty or has
  /// a zero byte of its own. So these two begin with a zero byte, which no other tab does, and a 0 or a
  /// 1; the second one also has its length in front.
  static func name(_ id: DraftID) -> String {
    var tab = Data(id.destinationID.utf8)
    if tab.isEmpty {
      tab = Data([0, 0])
    } else if tab.contains(0) {
      tab = Data([0, 1]) + Data("\(tab.count)".utf8) + [0] + tab
    }
    return hex(SHA256.hash(data: tab + [0] + Data(id.key.utf8)))
  }

  static func encode(_ record: DraftRecord) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      // The style cuts the digits after the milliseconds; half of one more makes it round.
      try container.encode(dates.format(date.wholeMilliseconds.addingTimeInterval(0.000_5)))
    }
    let body = try encoder.encode(record)
    encoder.outputFormatting = .sortedKeys
    var file = try encoder.encode(
      Header(
        bytes: body.count, format: format, sha256: hex(SHA256.hash(data: body)), version: version))
    file.append(0x0A)
    file.append(body)
    return file
  }

  static func isNewer(_ file: Data) -> Bool {
    guard let marker = try? JSONDecoder().decode(Marker.self, from: headerLine(file)) else {
      return false
    }
    return marker.format == format && marker.version > version
  }

  static func decode(_ file: Data, name: String) -> Content {
    let line = headerLine(file)
    let body = file.dropFirst(line.count + 1)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      try dates.parse(try decoder.singleValueContainer().decode(String.self)).wholeMilliseconds
    }
    guard let header = try? decoder.decode(Header.self, from: line), header.version <= version else {
      return isNewer(file) ? .newer : .damaged
    }
    guard file.count <= maxBytes, file.dropFirst(line.count).first == 0x0A,
      header.format == format, header.version == version, header.bytes == body.count,
      header.sha256 == hex(SHA256.hash(data: body)),
      let record = try? decoder.decode(DraftRecord.self, from: body), Self.name(record.id) == name
    else { return .damaged }
    return .record(record)
  }

  private static func headerLine(_ file: Data) -> Data {
    file.prefix(maxHeaderBytes).prefix { $0 != 0x0A }
  }

  private static func hex(_ digest: SHA256Digest) -> String {
    let digits = Array("0123456789abcdef".utf8)
    return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
  }

  private static let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}

/// Does the file work of one storage, one call at a time.
actor DraftFolder {
  private enum Kind: String { case draft, damaged, tmp }

  static let maxDamaged = 16
  /// Marks the temporary files of this process. `load` leaves them to a second storage that may be
  /// writing in the same folder.
  private static let process = UUID().uuidString

  private let directory: URL
  private let protection: FileProtectionType?
  private let excludedFromBackup: Bool
  /// The folder is out of the backup, so its files need no mark of their own.
  private var folderIsExcluded: Bool?
  private let files = FileManager.default

  init(directory: URL, protection: FileProtectionType?, excludedFromBackup: Bool) {
    self.directory = directory
    self.protection = protection
    self.excludedFromBackup = excludedFromBackup
  }

  func load() throws -> DraftArchive {
    var records: [DraftRecord] = []
    var damaged = 0
    var newer = 0
    for (url, kind) in try ownFiles() {
      let name = String(url.lastPathComponent.prefix(64))
      switch kind {
      case .damaged: continue
      case .tmp:
        if !url.lastPathComponent.contains(Self.process) { try? files.removeItem(at: url) }
      case .draft:
        guard let content = try read(url) else { continue }
        switch DraftFile.decode(content, name: name) {
        case .record(let record): records.append(record)
        case .newer: newer += 1
        case .damaged:
          damaged += 1
          // A folder that refuses this also refuses the save that could replace the file.
          let kept = "\(name).\(UUID().uuidString.prefix(8)).\(Kind.damaged.rawValue)"
          try? files.moveItem(at: url, to: directory.appendingPathComponent(kept))
        }
      }
    }
    if damaged > 0 { try dropOldDamagedFiles() }
    return DraftArchive(records: records, damaged: damaged, newerFormat: newer)
  }

  func save(_ record: DraftRecord) throws {
    let content = try DraftFile.encode(record)
    let name = DraftFile.name(record.id)
    try createFolder()
    let target = url(name)
    try refuseNewerVersion(target)
    let temporary = directory.appendingPathComponent(
      "\(name).\(Self.process).\(UUID().uuidString.prefix(8)).\(Kind.tmp.rawValue)")
    do {
      try write(content, to: temporary)
      guard rename(temporary.path, target.path) == 0 else { throw Self.systemError() }
    } catch {
      unlink(temporary.path)
      throw error
    }
  }

  func remove(_ id: DraftID) throws {
    let target = url(DraftFile.name(id))
    try refuseNewerVersion(target)
    try delete(target)
  }

  /// Tries every file, then throws the first problem.
  func removeAll() throws {
    var problem: (any Error)?
    for (url, kind) in try ownFiles() {
      do {
        if kind == .draft, let head = try read(url, upTo: DraftFile.maxHeaderBytes),
          DraftFile.isNewer(head)
        {
          continue
        }
        try delete(url)
      } catch { problem = problem ?? error }
    }
    if let problem { throw problem }
  }

  private func url(_ name: String) -> URL {
    directory.appendingPathComponent("\(name).\(Kind.draft.rawValue)")
  }

  /// Files with a name that this storage makes: 64 hexadecimal digits, then a known ending.
  private func ownFiles() throws -> [(URL, Kind)] {
    let all: [URL]
    do {
      all = try files.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])
    } catch where Self.isMissing(error) { return [] }
    return all.compactMap { url in
      let name = url.lastPathComponent
      guard let kind = Kind(rawValue: url.pathExtension),
        name.prefix(64).utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }),
        name.utf8.count == 70 && kind == .draft || name.dropFirst(64).hasPrefix(".") && kind != .draft,
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { return nil }
      return (url, kind)
    }
  }

  /// `nil` if the file is gone. Any other problem is thrown: a file that cannot be read now, for
  /// example because the device is locked, is not a damaged file.
  private func read(_ url: URL, upTo limit: Int = DraftFile.maxBytes + 1) throws -> Data? {
    do {
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      return try handle.read(upToCount: limit) ?? Data()
    } catch where Self.isMissing(error) { return nil }
  }

  private func refuseNewerVersion(_ target: URL) throws {
    if let head = try read(target, upTo: DraftFile.maxHeaderBytes), DraftFile.isNewer(head) {
      throw DraftFileError.newerVersion
    }
  }

  private func createFolder() throws {
    if !files.fileExists(atPath: directory.path) {
      var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
      if let protection { attributes[.protectionKey] = protection }
      try files.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: attributes)
      if excludedFromBackup { try exclude(directory) }
      folderIsExcluded = nil
    }
    if folderIsExcluded == nil {
      var fresh = directory
      fresh.removeAllCachedResourceValues()
      folderIsExcluded =
        try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }
  }

  private func write(_ content: Data, to url: URL) throws {
    let file = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw Self.systemError() }
    defer { close(file) }
    try content.withUnsafeBytes { bytes in
      var rest = bytes[...]
      while !rest.isEmpty {
        let written = Darwin.write(file, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
        if written > 0 { rest = rest.dropFirst(written) } else if errno != EINTR { throw Self.systemError() }
      }
    }
    if let protection {
      try files.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
    }
    if excludedFromBackup, folderIsExcluded != true { try exclude(url) }
    if fcntl(file, F_BARRIERFSYNC) == -1, fsync(file) == -1 { throw Self.systemError() }
  }

  private func exclude(_ url: URL) throws {
    var url = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  }

  private func delete(_ url: URL) throws {
    if unlink(url.path) != 0, errno != ENOENT { throw Self.systemError() }
  }

  private func dropOldDamagedFiles() throws {
    let damaged = try ownFiles().filter { $0.1 == .damaged }.map(\.0)
    let newestFirst = damaged.map { url in
      (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
    }.sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
    for (url, _) in newestFirst.dropFirst(Self.maxDamaged) { try? files.removeItem(at: url) }
  }

  private static func systemError() -> any Error {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
  }

  private static func isMissing(_ error: any Error) -> Bool {
    let code = (error as? CocoaError)?.code
    return code == .fileReadNoSuchFile || code == .fileNoSuchFile
  }
}
