import DiffsideCore
import SwiftUI

@MainActor
struct ImageThreads {
  let whole: [ReviewThread]
  let pins: [ReviewThread]
  let pending: ImagePoint?

  init(_ m: Review) {
    let board = m.discussions
    let visible = board.threads.filter {
      m.matchesCurrentImage($0.anchor)
        && (!$0.resolved || (board.visible && board.selected == $0.id))
    }
    whole = visible.filter { $0.anchor.side == .file }
    pins = visible.filter { $0.anchor.imagePoint != nil }.sorted {
      ($0.messages.first?.date ?? .distantPast) < ($1.messages.first?.date ?? .distantPast)
    }
    pending = board.panelAnchor.flatMap { m.matchesCurrentImage($0) ? $0.imagePoint : nil }
  }
}

extension ImagePoint {
  var spokenBounds: String {
    let right = x + (areaWidth ?? 1) - 1
    let bottom = y + (areaHeight ?? 1) - 1
    return areaWidth == nil
      ? String(localized: "Точка. Координаты x \(x), y \(y).")
      : String(localized: "Левый верхний угол — x \(x), y \(y). Правый нижний — x \(right), y \(bottom). Ширина в пикселях — \(areaWidth ?? 1), высота — \(areaHeight ?? 1).")
  }
}

struct ImageReviewBar: View {
  let m: Review
  let prepared: PicturePresentation

  var body: some View {
    let threads = ImageThreads(m)
    VStack(spacing: 0) {
      Divider()
      if !threads.whole.isEmpty {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(threads.whole) { thread in
              wholeRow(thread)
            }
          }
        }
        .frame(height: CGFloat(min(threads.whole.count, 2)) * 32)
        Divider()
      }
      if let pair = prepared.pair {
        HStack(spacing: 12) {
          if prepared.placing {
            if let cursor = prepared.cursor {
              Text(cursor.label).monospacedDigit().accessibilityLabel(cursor.spokenBounds)
              Button("Продолжить ↩") { m.newComment(at: cursor) }
            } else {
              ViewThatFits(in: .horizontal) {
                Label("Стрелки — сдвиг · ⇧ — размер · ⌥ — шаг 10 пикселей · ↩ — продолжить", systemImage: "keyboard")
                Label(
                  "На новом изображении поставьте точку или выделите область", systemImage: "scope")
                Text("Укажите точку или область на новом изображении")
                Text("Укажите точку или область")
              }.foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 0)
            Button("Отмена  ⎋") { prepared.placing = false }.fixedSize()
          } else {
            let zoom = pair.zoomLabel()
            if pair.new != nil {
              Button("Точка или область", systemImage: "scope") { m.beginImageComment() }
                .fixedSize()
                .help(
                  "Выберите место на новом изображении для метки или выделите область мышью. Стрелки перемещают метку, ⇧ со стрелками меняет размер, ⌥ увеличивает шаг до 10 пикселей. Нажмите ↩, чтобы написать комментарий."
                )
            }
            Spacer(minLength: 0)
            if prepared.actualSize || prepared.hidePins {
              let status = [
                prepared.actualSize ? zoom : nil,
                prepared.hidePins ? String(localized: "Метки скрыты") : nil,
              ].compactMap { $0 }
              ViewThatFits(in: .horizontal) {
                Text(status.joined(separator: " · "))
                Text(status.joined(separator: "\n")).lineLimit(2).multilineTextAlignment(.trailing)
              }.font(.caption).foregroundStyle(.secondary)
            }
            Menu {
              Button(prepared.actualSize ? String(localized: "Вписать в окно") : zoom) {
                prepared.actualSize.toggle()
              }
              if pair.new != nil {
                Button(prepared.hidePins ? String(localized: "Показать метки") : String(localized: "Скрыть метки")) {
                  prepared.hidePins.toggle()
                }
                Button("Выделить область с клавиатуры") { m.startKeyboardRegion() }
              }
              if !threads.pins.isEmpty { Divider() }
              ForEach(Array(threads.pins.enumerated()), id: \.element.id) { i, t in
                Button("\(i + 1) · \(t.anchor.imagePoint?.label ?? "")   \(t.teaser)") {
                  prepared.hidePins = false
                  m.openThread(t)
                }
              }
            } label: {
              Label("\(threads.pins.count)", systemImage: "mappin.circle")
            }
            .menuStyle(.borderlessButton).fixedSize().help("Масштаб и метки")
            .accessibilityLabel("Масштаб и метки. Всего меток — \(threads.pins.count).")
          }
        }
        .lineLimit(1).buttonStyle(.borderless).padding(.horizontal, 14).frame(height: 34)
      }
    }
    .font(.callout)
    .disabled(m.busy || m.pending != nil)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private func wholeRow(_ thread: ReviewThread) -> some View {
    let board = m.discussions
    let selected = board.visible && board.selected == thread.id
    return Button {
      m.openThread(thread)
    } label: {
      HStack(spacing: 8) {
        if board.unread.contains(thread.id) {
          Circle().fill(Color.accentColor).frame(width: 6, height: 6)
        }
        Label("Всё изображение", systemImage: "photo").fontWeight(.medium)
        if !thread.published {
          Text("Черновик").font(.caption).foregroundStyle(.orange)
        } else if thread.resolved {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel(
            "Решено")
        }
        Text(verbatim: thread.messages.first?.body ?? "").foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Label("\(thread.messages.count)", systemImage: "bubble.left").foregroundStyle(.secondary)
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }
      .lineLimit(1).padding(.horizontal, 14).frame(height: 32)
      .background(selected ? Color.accentColor.opacity(0.13) : Color.clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Всё изображение · \(thread.teaser)")
    .contextMenu { RemoveDiscussion(board: board, thread: thread) }
  }
}

extension ReviewThread {
  fileprivate var teaser: String {
    String((messages.first?.body ?? "").prefix(84)).replacingOccurrences(of: "\n", with: " ")
  }
}

struct ImagePinLayout {
  let center: CGPoint
  let badge: CGPoint
  let region: CGRect?

  static func arrange(_ points: [ImagePoint], on picture: DiffsideCore.PreviewImage, size: CGSize, from: CGFloat)
    -> [ImagePinLayout?]
  {
    var occupied = [CGPoint]()
    return points.map { point -> ImagePinLayout? in
      guard let pixel = picture.position(of: point, in: size) else { return nil }
      let rect = picture.region(of: point, in: size)
      let center = rect.map { CGPoint(x: $0.maxX, y: $0.minY) } ?? pixel
      guard center.x >= from else { return nil }
      let dy: CGFloat = rect == nil && center.y < size.height / 2 ? 19 : -19
      let dx: CGFloat = center.x < size.width - 35 ? 19 : -19
      let offsets: [(CGFloat, CGFloat)] = [
        (dx, dy), (-dx, dy), (dx, -dy), (-dx, -dy),
        (0, dy * 2), (dx * 2, 0), (0, -dy * 2), (-dx * 2, 0),
      ]
      let left = min(size.width, from + 13)
      let options = offsets.map { offset in
        CGPoint(
          x: max(left, min(size.width - 13, center.x + offset.0)),
          y: max(0, min(max(13, size.height - 13), max(13, center.y + offset.1))))
      }
      let badge =
        options.first { candidate in
          hypot(candidate.x - center.x, candidate.y - center.y) >= 17
            && !occupied.contains { hypot(candidate.x - $0.x, candidate.y - $0.y) < 28 }
        } ?? options[0]
      occupied.append(badge)
      return ImagePinLayout(center: center, badge: badge, region: rect)
    }
  }
}

struct ImagePins: View {
  let m: Review
  let prepared: PicturePresentation
  let picture: DiffsideCore.PreviewImage
  let size: CGSize
  let from: CGFloat
  @State private var hover: CGPoint?
  @State private var drag: ImagePoint?

  var body: some View {
    ZStack(alignment: .topLeading) {
      if prepared.placing {
        placement
        if let point = prepared.cursor, let pos = picture.position(of: point, in: size) {
          if let rect = picture.region(of: point, in: size) {
            area(rect, selected: true).allowsHitTesting(false)
          }
          Image(systemName: "scope").font(.title2).foregroundStyle(Color.accentColor)
            .position(pos).allowsHitTesting(false).accessibilityLabel(point.spokenBounds)
        }
      } else if !prepared.hidePins {
        let threads = ImageThreads(m)
        let points =
          threads.pins.compactMap(\.anchor.imagePoint) + [threads.pending].compactMap { $0 }
        let layout = ImagePinLayout.arrange(points, on: picture, size: size, from: from)
        ForEach(Array(threads.pins.enumerated()), id: \.element.id) { i, thread in
          if let point = thread.anchor.imagePoint, let pin = layout[i] {
            if let rect = pin.region {
              area(rect, selected: m.discussions.visible && m.discussions.selected == thread.id)
            }
            marker(thread, number: i + 1, point: point)
              .modifier(PinLocation(pin: pin))
              .zIndex(m.discussions.selected == thread.id ? 1 : 0)
          }
        }
        if threads.pending != nil, let pin = layout[threads.pins.count] {
          if let rect = pin.region { area(rect, selected: true) }
          Image(systemName: "plus").font(.system(size: 12, weight: .bold))
            .modifier(PinStyle(selected: true, resolved: false))
            .modifier(PinLocation(pin: pin))
            .zIndex(2)
            .allowsHitTesting(false)
        }
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  private func area(_ rect: CGRect, selected: Bool) -> some View {
    Rectangle()
      .fill(Color.accentColor.opacity(selected ? 0.15 : 0.045))
      .overlay(Rectangle().stroke(.white, lineWidth: selected ? 4 : 2.5))
      .overlay(Rectangle().stroke(Color.accentColor, lineWidth: selected ? 2.5 : 1.5))
      .frame(width: rect.width, height: rect.height)
      .position(x: rect.midX, y: rect.midY)
      .frame(width: size.width, height: size.height)
      .mask(alignment: .trailing) { Rectangle().frame(width: max(0, size.width - from)) }
      .allowsHitTesting(false)
      .zIndex(selected ? -1 : -2)
  }

  private var placement: some View {
    Rectangle().fill(.clear)
      .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false))
      .overlay(alignment: .topLeading) {
        if let drag, let rect = picture.region(of: drag, in: size) {
          area(rect, selected: true)
        }
        if let hover, let point = drag ?? picture.point(at: hover, in: size) {
          Image(systemName: "scope").font(.system(size: 22, weight: .medium))
            .foregroundStyle(.white).shadow(color: .black, radius: 2).position(hover)
            .allowsHitTesting(false)
          Text(point.label).font(.system(.caption, design: .monospaced))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(.white).background(.black.opacity(0.8), in: Capsule())
            .fixedSize()
            .position(
              x: max(66, min(size.width - 66, hover.x)),
              y: hover.y < 38 ? hover.y + 26 : hover.y - 26
            )
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        if case .active(let p) = phase { hover = p } else { hover = nil }
      }
      .onDisappear {
        hover = nil
        drag = nil
      }
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
          .onChanged { value in
            drag = picture.selection(from: value.startLocation, to: value.location, in: size)
          }
          .onEnded { value in
            drag = nil
            guard prepared === m.picture, prepared.placing,
              let point = picture.selection(from: value.startLocation, to: value.location, in: size)
            else { return }
            m.newComment(at: point)
          })
  }

  private func marker(_ thread: ReviewThread, number: Int, point: ImagePoint) -> some View {
    let board = m.discussions
    let selected = board.visible && board.selected == thread.id
    let description =
      String(localized: "Метка \(number) · \(point.label) · ") + (thread.published ? "" : String(localized: "Черновик · "))
      + thread.teaser
    return Button {
      m.openThread(thread)
    } label: {
      Text("\(number)").font(.system(size: 11, weight: .bold, design: .rounded))
        .minimumScaleFactor(0.7).lineLimit(1)
        .modifier(PinStyle(selected: selected, resolved: thread.resolved))
        .overlay(alignment: .topTrailing) {
          if board.unread.contains(thread.id) {
            Circle().fill(.blue).frame(width: 9, height: 9).overlay(
              Circle().stroke(.white, lineWidth: 1))
          }
        }
    }
    .buttonStyle(.plain).help(description).accessibilityLabel(description)
  }
}

private struct PinLocation: ViewModifier {
  let pin: ImagePinLayout

  func body(content: Content) -> some View {
    let center = pin.center
    let badge = pin.badge
    let dx = badge.x - center.x
    let dy = badge.y - center.y
    ZStack(alignment: .topLeading) {
      Path { path in
        path.move(to: CGPoint(x: center.x + dx * 0.15, y: center.y + dy * 0.15))
        path.addLine(to: badge)
        path.addEllipse(in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
      }
      .stroke(.white, lineWidth: 1.6)
      .shadow(color: .black, radius: 1.25)
      .allowsHitTesting(false)
      content.position(badge)
    }
  }
}

private struct PinStyle: ViewModifier {
  let selected: Bool
  let resolved: Bool

  func body(content: Content) -> some View {
    content
      .foregroundStyle(.white)
      .frame(width: 22, height: 22)
      .background(resolved ? Color.green : Color.accentColor, in: Circle())
      .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
      .overlay {
        if selected { Circle().strokeBorder(.white, lineWidth: 1.5).padding(-4) }
      }
      .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
      .contentShape(Circle())
  }
}
