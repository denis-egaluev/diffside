import Testing
import DiffsideCore
import AppKit

@Test("Git identities, worktree overrides, privacy and local photos")
@MainActor
func reviewerProfile() throws {
  let fixture = try Fixtures()
  defer { fixture.remove() }
  let directory = fixture.folder
  let folder = directory.appendingPathComponent("profile", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let git = try Git(folder)
  _ = try git.run(["init", "-q", "-b", "main"])
  func config(_ key: String, _ value: String) throws {
    _ = try git.run(["config", "--local", key, value])
  }

  try config("user.name", "")
  try config("user.email", "")
  try #require(GitIdentity.read(git) == nil, "empty local overrides shadow inherited values")
  let include = folder.appendingPathComponent("profile.inc")
  try Data("[user]\n\tname = Анна ван Петрова\n\temail = MyEmailAddress@example.com\n".utf8)
    .write(to: include)
  try config("includeIf.onbranch:main.path", include.path)
  guard let initial = GitIdentity.read(git) else { throw Problem("Missing included identity") }
  try #require(initial.name == "Анна ван Петрова" && initial.initials == "АП", "conditional include")
  // SHA-256 of myemailaddress@example.com, the normalized fixture above.
  let expectedEmailDigest = "84059b07d4be67b806386c0aad8070a23f18836bbaae342275dc0a83414c32ee"
  try #require(initial.photoKey == expectedEmailDigest, "Gravatar sample for trimmed lowercase email")
  try #require(
    initial.gravatarURL?.absoluteString
      == "https://gravatar.com/avatar/\(initial.photoKey)?s=128&d=404&r=g",
    "only the hash and fixed options appear in the URL")

  try config("extensions.worktreeConfig", "true")
  _ = try git.run(["config", "--worktree", "user.name", "Alex"])
  guard let personal = GitIdentity.read(git) else { throw Problem("Missing worktree identity") }
  try #require(
    personal.name == "Alex" && personal.initials == "A" && personal.photoKey == initial.photoKey,
    "worktree override preserves the included email")
  _ = try git.run(["config", "--worktree", "user.email", "alex@example.invalid"])
  try #require(GitIdentity.read(git)?.photoKey != initial.photoKey, "distinct email, distinct photo")
  let missing = GitIdentity(fields: ["user.name\nAlex", "user.email\n  "], root: folder.path)
  try #require(missing != nil && missing?.gravatarURL == nil, "no remote lookup without email")
  try #require(
    missing?.photoKey != GitIdentity(fields: ["user.name\nAlex"], root: "/other")?.photoKey,
    "name-only local photos are scoped to a worktree")
  try #require(
    GitIdentity(fields: ["user.name\nbad\nname", "user.email\nbad email"], root: "/") == nil,
    "reject invalid labels")
  let domain = "local.diffside.test.profile." + UUID().uuidString
  let defaults = UserDefaults(suiteName: domain)!
  defer { defaults.removePersistentDomain(forName: domain) }
  let photo = ReviewerPhoto(key: initial.photoKey, defaults: defaults)
  let profile = ReviewerProfile(identity: initial, photo: photo)
  let reviewer = try ReviewMessage(.reviewer, "Comment")
  let agent = try ReviewMessage(.agent, "Reply", agentName: "Atlas", clientName: "Codex")
  try #require(
    profile.displayName(for: reviewer) == initial.name
      && profile.displayName(for: agent) == "Atlas",
    "only reviewer messages use the Git name")
  let message =
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(reviewer)) as! [String: Any]
  try #require(
    Set(message.keys) == ["id", "author", "body", "date"], "no Git identity in published messages")

  let png = try PhotoSource.local(
    Fixtures.tests.deletingLastPathComponent().appendingPathComponent("Resources/ru.lproj/Tour/compare.png"))
  let rep = NSBitmapImageRep(data: png)
  try #require(rep?.pixelsWide == 128 && rep?.pixelsHigh == 128, "thumbnail size")
  try photo.save(png)
  try #require(
    ReviewerPhoto(key: personal.photoKey, defaults: defaults).image != nil, "restore photo")
  try #require(ReviewerPhoto(key: "different", defaults: defaults).image == nil, "profile isolation")
  do {
    try photo.save(PhotoSource.thumbnail(Data("corrupt".utf8)))
    throw Problem("Accepted invalid image")
  } catch PhotoError.invalid {}
  try #require(photo.image != nil, "failed replacement does not discard the current picture")
  photo.remove()
  try #require(ReviewerPhoto(key: initial.photoKey, defaults: defaults).image == nil, "removed photo")
  print(
    "Git identity, overrides, initials, reviewer privacy, avatar identifiers and local photos passed"
  )
}
