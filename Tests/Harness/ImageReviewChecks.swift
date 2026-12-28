import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
  func imageReviewTests(_ photo: Review, _ w: NSWindow) async throws {
    let board = photo.discussions
    let point = ImagePoint(x: 644, y: 132, width: 1440, height: 504)
    let outside = ImagePoint(x: 1440, y: 0, width: 1440, height: 504)
    photo.newComment(at: outside)
    try check(board.composing == nil, "reject points outside the new image")
    photo.newComment()
    try check(board.panelAnchor?.imageScope == (english ? "Entire Image" : "Всё изображение"), "image file comment")
    board.text = "Проверьте длину маршрута с учётом новой остановки."
    photo.beginImageComment()
    try check(!photo.picture.placing && board.hasText, "protect unfinished comment")
    await board.save()
    guard let general = ImageThreads(photo).whole.first else {
      throw Problem("Missing image comment")
    }
    let decoded = try JSONDecoder().decode(
      ReviewAnchor.self, from: JSONEncoder().encode(general.anchor))
    try check(decoded.imagePoint == nil && decoded.imageScope != nil, "legacy image comment")
    photo.openThread(general)
    board.text = "Ответ в процессе"
    photo.beginImageComment()
    try check(
      !photo.picture.placing && board.panelThread?.id == general.id && board.hasText,
      "keep an unfinished image reply")
    board.text = ""
    photo.beginImageComment()
    try check(
      photo.picture.placing && board.panelThread == nil && board.panelAnchor == nil,
      "leave the previous discussion before picking a point")
    board.visible = false
    photo.imageMode = .sideBySide
    try await capture("image-placement", w)
    photo.imageMode = .wipe
    photo.dividerPosition = 0.79
    photo.newComment(at: point)
    try check(
      board.panelAnchor?.side == .new && board.panelAnchor?.line == nil
        && ImageThreads(photo).pending == point && photo.dividerPosition < 0.44
        && !photo.picture.placing, "show point in the new part of the wipe")
    board.text = "У смотровой значок перекрывает маршрут. Можно сдвинуть его выше?"
    await board.save(asDraft: true)
    guard let draft = ImageThreads(photo).pins.first, let review = board.review else {
      throw Problem("Missing point draft")
    }
    let client = ReviewClient(
      executable: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(ReviewTarget.helperName)"),
      database: board.location, clientInfo: ["name": "codex_cli_rs", "version": "1"])
    let query = ["worktree": photo.path, "branch": review.scope.branch]
    let published = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    try check(
      published?.count == 1 && published?.first?["thread_id"] as? String == general.id,
      "private point not shared")
    await board.apply(.publish, to: draft)
    let items = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    let anchor =
      items?.first { $0["thread_id"] as? String == draft.id }?["anchor"] as? [String: Any]
    try check(
      anchor?["side"] as? String == "new" && anchor?["line"] == nil
        && anchor?["imagePoint"] as? [String: Int] == [
          "x": 644, "y": 132, "width": 1440, "height": 504,
        ],
      "MCP reports original image pixels")
    _ = try client.call(
      "reply",
      [
        "review_id": review.id, "thread_id": draft.id,
        "after_message_id": draft.messages[0].id, "agent_name": "Atlas",
        "body": "Да, подниму значок к подписи и проверю на обоих размерах карты.",
      ])
    await board.sync()
    guard let pin = ImageThreads(photo).pins.first, pin.messages.count == 2,
      pin.anchor.imagePoint == point
    else { throw Problem("MCP reply lost the image point") }
    let create: [String: Any] = [
      "worktree": photo.path, "path": "TrailMap.png",
      "image_x": 1286, "image_y": 147, "body": "Финиш остался на месте?", "agent_name": "Atlas",
    ]
    for bad: [String: Any] in [
      ["side": "old"], ["image_x": 1440], ["image_y": -1], ["line": 2],
      ["area_width": 8], ["area_width": 220, "area_height": 100],
      ["area_width": 0, "area_height": 20],
      ["path": "TrailRoute.swift"],
    ] {
      _ = try client.call(
        "create_thread", create.merging(bad) { _, value in value }, expectError: true)
    }
    _ = try client.call("create_thread", create.filter { $0.key != "image_y" }, expectError: true)
    _ = try client.call("create_thread", create)
    await board.sync()
    try check(ImageThreads(photo).pins.count == 2, "agent point shown on the same image")
    photo.dividerPosition = 0.87
    photo.openThread(pin)
    try check(photo.dividerPosition < 0.44 && board.panelThread?.id == pin.id, "reveal covered pin")
    w.setContentSize(NSSize(width: 1490, height: 780))
    try await capture("image-review", w)
    photo.imageMode = .difference
    try await capture("image-review-difference", w)
    photo.imageMode = .sideBySide
    board.visible = false
    try await capture("image-review-side", w)
    board.visible = true
    await board.apply(.resolve(true), to: pin)
    try check(ImageThreads(photo).pins.count == 1, "resolved marker hidden")
    guard let closed = board.threads.first(where: { $0.resolved }) else {
      throw Problem("No resolved marker")
    }
    photo.openThread(closed)
    try check(ImageThreads(photo).pins.count == 2, "inspect resolved point")
    await board.apply(.resolve(false), to: closed)
    photo.openThread(general)
    try check(
      board.panelThread?.id == general.id && ImageThreads(photo).pins.count == 2,
      "navigate to whole image discussion")
    guard let new = photo.picture.pair?.new else { throw Problem("Missing image") }
    let layout = ImagePinLayout.arrange(
      [point, point, point], on: new,
      size: CGSize(width: 720, height: 252), from: 0
    ).compactMap { $0 }
    try check(
      layout.count == 3 && layout[0].badge != layout[1].badge
        && layout[1].badge != layout[2].badge && layout[2].badge != layout[0].badge,
      "separate nearby badges")
    let rectangle = ImagePoint(
      x: 33, y: 29, width: 1440, height: 504, areaWidth: 393, areaHeight: 84)
    photo.beginImageComment()
    photo.newComment(at: rectangle)
    board.text = "Проверьте время в плашке после добавления остановки."
    await board.save()
    let near = create.merging(["image_x": 649, "image_y": 130, "body": "Оставить значок бинокля?"])
    { _, value in value }
    _ = try client.call("create_thread", near)
    await board.sync()
    guard
      let areaThread = ImageThreads(photo).pins.first(where: { $0.anchor.imagePoint == rectangle })
    else {
      throw Problem("Area missing after reload")
    }
    let listed = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    let region =
      listed?.first(where: { $0["thread_id"] as? String == areaThread.id })?["anchor"]
      as? [String: Any]
    try check((region?["imagePoint"] as? [String: Int])?["areaWidth"] == 393, "MCP reads region")
    try check(await board.snapshot(for: areaThread.id) != nil, "original area image retained")
    try check(
      listed?.allSatisfy { $0["snapshot"] == nil } == true,
      "local images never included in MCP payloads")
    photo.columns = .detailOnly
    photo.imageMode = .wipe
    photo.openThread(areaThread)
    try await capture("image-region", w)
    photo.imageMode = .sideBySide
    try await capture("image-region-side", w)
    for n in 1...4 {
      let extra = near.merging(["body": "Повторная проверка №" + String(n)]) { _, value in value }
      _ = try client.call("create_thread", extra)
    }
    await board.sync()
    try check(ImageThreads(photo).pins.count == 8, "eight overlapping pins retained in the menu")
    for marker in ImageThreads(photo).pins {
      photo.openThread(marker)
      try check(board.panelThread?.id == marker.id, "each crowded marker can still open")
    }
    photo.openThread(areaThread)
    let initialDivider = photo.dividerPosition
    photo.picture.hidePins = true
    photo.picture.actualSize = true
    try await capture("image-unmarked", w)
    try check(
      photo.dividerPosition == initialDivider && ImageThreads(photo).pins.count == 8,
      "hiding keeps image markers and wipe")
    photo.startKeyboardRegion()
    photo.picture.move(124, resizing: true, step: 10)
    photo.picture.move(125, resizing: true, step: 10)
    photo.picture.move(123, resizing: false, step: 10)
    let cursor = photo.picture.cursor
    try check(
      cursor?.x == 710 && cursor?.areaWidth == 11 && cursor?.areaHeight == 11, "keyboard rectangle")
    try await capture("image-keyboard", w)
    photo.picture.placing = false
    photo.picture.actualSize = false
    let specified = create.merging(["area_width": 42, "area_height": 61]) { _, value in value }
    _ = try client.call("create_thread", specified)
    await board.sync()
    try check(
      board.threads.contains { $0.anchor.imagePoint?.areaHeight == 61 }, "MCP creates region")
    photo.openThread(pin)
    await board.apply(.deleteMessage(pin.messages[1].id), to: pin)
    try check(board.error != nil && board.panelThread?.messages.count == 2, "stale delete rejected")
    guard let refreshed = board.panelThread else { throw Problem("Missing refreshed thread") }
    await board.apply(.deleteMessage(refreshed.messages[1].id), to: refreshed)
    try check(board.panelThread?.messages.count == 1, "delete a reply")
    guard let final = board.panelThread else { throw Problem("Missing selected pin") }
    await board.apply(.deleteThread, to: final)
    try check(
      board.panelThread == nil && !ImageThreads(photo).pins.contains { $0.id == pin.id },
      "delete a thread and its badge")
    photo.columns = .all
    board.reset()
    board.visible = false
    photo.imageMode = .difference
    w.setContentSize(NSSize(width: 1360, height: 780))
    print(
      "Image review passed: whole file, points, drafts, MCP creation and replies, resolve and wipe")
  }
}
