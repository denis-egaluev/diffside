import DiffsideCore
import AppKit
import CryptoKit
import ImageIO
import SwiftUI

// Read only the identity for this checkout. Git resolves includes and worktree overrides.
struct GitIdentity: Hashable, Sendable {
  let name: String?
  let email: String?
  let photoKey: String

  static func read(_ git: Git) -> Self? {
    #if TOUR_SHOTS
      // Never put the developer's name or photo in bundled screenshots.
      return nil
    #else
      guard
        let data = try? git.run(
          ["config", "--includes", "--null", "--get-regexp", #"^user\.(name|email)$"#],
          accepting: [0, 1], limit: 65536)
      else { return nil }
      return GitIdentity(fields: data.fields, root: git.root.path)
    #endif
  }

  init?(fields: [String], root: String) {
    var values = [String: String]()
    for entry in fields {
      let pair = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
      guard let key = pair.first else { continue }
      values[String(key)] = pair.count == 2 ? String(pair[1]) : ""
    }
    func value(_ key: String) -> String? {
      guard let text = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty, text.utf8.count <= 512,
        text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
      else { return nil }
      return text
    }
    name = value("user.name")
    email = value("user.email").flatMap { address in
      let parts = address.split(separator: "@", omittingEmptySubsequences: false)
      guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
        address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
      else { return nil }
      return address
    }
    guard name != nil || email != nil else { return nil }
    // Without an email, avoid sharing a photo just because two repositories use the same name.
    let key = email?.lowercased() ?? "local\0\(root)\0\(name ?? "")"
    photoKey = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  var initials: String {
    let parts = name?.split(whereSeparator: \.isWhitespace) ?? []
    guard let first = parts.first?.first else { return "" }
    var result = String(first)
    if parts.count > 1, let last = parts.last?.first { result.append(last) }
    return String(result.uppercased().prefix(2))
  }

  var gravatarURL: URL? {
    guard email != nil else { return nil }
    return URL(string: "https://gravatar.com/avatar/\(photoKey)?s=128&d=404&r=g")
  }
}

// The same photo is shared by open tabs with the same Git email. Never serialize the profile
// into a discussion, a session bookmark, a log, or an MCP response.
@MainActor
struct ReviewerProfile {
  let identity: GitIdentity
  let photo: ReviewerPhoto

  func displayName(for message: ReviewMessage) -> String {
    message.author == .reviewer ? identity.name ?? message.displayName : message.displayName
  }
}

@MainActor @Observable
final class ReviewerPhoto {
  private let defaults: UserDefaults?
  private let key: String
  private(set) var image: NSImage?

  init(key: String, defaults: UserDefaults?) {
    self.defaults = defaults
    self.key = "reviewerPhoto." + key
    image = defaults?.data(forKey: self.key).flatMap { NSImage(data: $0) }
  }

  func save(_ thumbnail: Data) throws {
    guard let next = NSImage(data: thumbnail) else { throw PhotoError.invalid }
    defaults?.set(thumbnail, forKey: key)
    image = next
  }

  func remove() {
    defaults?.removeObject(forKey: key)
    image = nil
  }
}

enum PhotoError: LocalizedError {
  case invalid, missing, unavailable

  var errorDescription: String? {
    switch self {
    case .invalid: String(localized: "Выберите другой файл изображения.")
    case .missing: String(localized: "В Gravatar нет фото для этого адреса.")
    case .unavailable: String(localized: "Gravatar недоступен. Попробуйте позже.")
    }
  }
}

enum PhotoSource {
  // Always re-encode, discarding the original path, metadata and additional frames.
  static func thumbnail(_ data: Data) throws -> Data {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 256,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let canvas = CGContext(
        data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw PhotoError.invalid }
    let factor = 128 / CGFloat(min(image.width, image.height))
    let w = CGFloat(image.width) * factor
    let h = CGFloat(image.height) * factor
    canvas.interpolationQuality = .high
    canvas.draw(image, in: CGRect(x: (128 - w) / 2, y: (128 - h) / 2, width: w, height: h))
    let output = NSMutableData()
    guard let result = canvas.makeImage(),
      let target = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
    else { throw PhotoError.invalid }
    CGImageDestinationAddImage(target, result, nil)
    guard CGImageDestinationFinalize(target) else { throw PhotoError.invalid }
    return output as Data
  }

  static func local(_ file: URL) throws -> Data {
    let limit = 32_000_000
    guard file.isFileURL else { throw PhotoError.invalid }
    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard info.isRegularFile == true, let size = info.fileSize, size <= limit
    else { throw PhotoError.invalid }
    return try thumbnail(Data(contentsOf: file, options: .mappedIfSafe))
  }

  // Fetch only on an explicit request in Settings. No shared cookies, cache or credentials.
  static func gravatar(_ identity: GitIdentity) async throws -> Data {
    guard let url = identity.gravatarURL else { throw PhotoError.missing }
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(
      for: URLRequest(url: url), delegate: NoRedirect())
    guard let http = response as? HTTPURLResponse else { throw PhotoError.unavailable }
    if http.statusCode == 404 { throw PhotoError.missing }
    let limit = 1_000_000
    guard http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true,
      http.expectedContentLength <= limit
    else { throw PhotoError.unavailable }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw PhotoError.invalid }
      data.append(byte)
    }
    return try thumbnail(data)
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}

struct ReviewerAvatar: View {
  let profile: ReviewerProfile
  let size: CGFloat

  var body: some View {
    Group {
      if let image = profile.photo.image {
        Image(nsImage: image).resizable().interpolation(.high)
      } else if !profile.identity.initials.isEmpty {
        Circle().fill(Color.indigo.gradient).overlay {
          Text(verbatim: profile.identity.initials)
            .font(.system(size: size * 0.41, weight: .semibold, design: .rounded))
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: size * 0.82)
        }
      } else {
        Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }
}
