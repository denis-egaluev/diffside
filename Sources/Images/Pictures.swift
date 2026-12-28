import DiffsideCore
import SwiftUI

@MainActor @Observable
final class PicturePresentation {
  var pair: PicturePair?
  var difference: PicturePair.Difference?
  var placing = false { didSet { if !placing { cursor = nil } } }
  var hidePins = false
  var actualSize = false
  var cursor: ImagePoint?

  func move(_ key: UInt16, resizing: Bool, step: Int) {
    guard placing, let new = pair?.new else { return }
    let previous = cursor
    var w = previous?.areaWidth ?? 1
    var h = previous?.areaHeight ?? 1
    var x = previous?.x ?? new.width / 2
    var y = previous?.y ?? new.height / 2
    let dx = key == 123 ? -step : key == 124 ? step : 0
    let dy = key == 126 ? -step : key == 125 ? step : 0
    if resizing {
      w = max(1, min(new.width - x, w + dx))
      h = max(1, min(new.height - y, h + dy))
    } else {
      x = max(0, min(new.width - w, x + dx))
      y = max(0, min(new.height - h, y + dy))
    }
    let area = w > 1 || h > 1
    cursor = ImagePoint(
      x: x, y: y, width: new.width, height: new.height,
      areaWidth: area ? w : nil, areaHeight: area ? h : nil)
    if let cursor, NSWorkspace.shared.isVoiceOverEnabled {
      AccessibilityNotification.Announcement(cursor.spokenBounds).post()
    }
  }
}

struct Pictures: View {
  @Bindable var m: Review
  let data: DiffsideCore.Preview
  let prepared: PicturePresentation
  private var pair: PicturePair? { prepared.pair }
  private var difference: PicturePair.Difference? { prepared.difference }
  @Environment(\.displayScale) private var displayScale
  @State private var scrollOffset = CGPoint.zero
  @State private var error: String?
  @State private var comparisonError: String?

  var body: some View {
    VStack(spacing: 0) {
      if let pair {
        VStack(spacing: 0) {
          GeometryReader { area in
            if prepared.actualSize {
              magnified(pair, area: area.size)
            } else {
              presentation(pair, area: area.size)
            }
          }
          if pair.both && m.imageMode == .difference {
            if prepared.placing {
              differenceControls(pair).hidden()
            } else {
              differenceControls(pair)
            }
          }
        }.padding(18)
        if let message = comparisonError, m.imageMode == .difference {
          Text(message).foregroundStyle(.secondary).padding(.bottom, 12)
        }
        if pair.reduced {
          Text("Diffside сравнивает уменьшенные копии изображений.")
            .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
        }
        ImageReviewBar(m: m, prepared: prepared)
          .onChange(of: m.imageMode, initial: true) { _, _ in m.revealImagePoint() }
      } else if let error {
        ContentUnavailableView("Не удалось показать изображение", systemImage: "photo", description: Text(error))
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .underPageBackgroundColor))
    .task {
      guard pair == nil else { return }
      do {
        let images = try await ImageReader.shared.decode(data)
        try Task.checkCancellation()
        prepared.pair = images
      } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
    .task(id: m.imageMode == .difference && pair?.both == true) {
      guard m.imageMode == .difference, let pair, pair.both, difference == nil else { return }
      comparisonError = nil
      do {
        let result = try await ImageReader.shared.changes(pair)
        try Task.checkCancellation()
        prepared.difference = result
      } catch is CancellationError {} catch { comparisonError = error.localizedDescription }
    }
    .onChange(of: m.imageMode) { _, _ in m.tabs?.save() }
    .onChange(of: prepared.actualSize) { _, _ in scrollOffset = .zero }
  }

  private func magnified(_ pair: PicturePair, area: CGSize) -> some View {
    let separate = pair.both && m.imageMode == .sideBySide
    let width = CGFloat(max(pair.new?.width ?? 0, pair.old?.width ?? 0)) / displayScale
    let height = CGFloat(max(pair.new?.height ?? 0, pair.old?.height ?? 0)) / displayScale
    let canvas = CGSize(width: width, height: height)
    let viewport = CGSize(width: separate ? (area.width - 22) / 2 : area.width, height: area.height)
    return HStack(spacing: 22) {
      if separate, let old = pair.old, let new = pair.new {
        viewportPane(pair, canvas, viewport, before: true) {
          version(old, before: true, pair: pair, canvas: canvas)
        }
        viewportPane(pair, canvas, viewport, before: false) {
          version(new, before: false, pair: pair, canvas: canvas)
        }
      } else {
        viewportPane(pair, canvas, viewport, before: false) {
          presentation(
            pair,
            area: CGSize(width: max(width, area.width), height: max(height + 84, area.height)),
            exact: canvas)
        }
      }
    }
  }

  private func viewportPane<Content: View>(
    _ pair: PicturePair, _ canvas: CGSize, _ viewport: CGSize,
    before: Bool, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    let anchor = m.discussions.panelAnchor ?? m.discussions.panelThread?.anchor
    let point =
      prepared.cursor ?? anchor.flatMap { m.matchesCurrentImage($0) ? $0.imagePoint : nil }
    return ImageViewport(offset: $scrollOffset, size: viewport) {
      content()
    }
    .onChange(of: point, initial: true) { _, point in
      guard !before, let point, let new = pair.new,
        let pos = new.position(
          of: point,
          in: pair.drawnSize(of: new, in: canvas))
      else { return }
      scrollOffset = CGPoint(
        x: max(0, min(canvas.width - viewport.width, pos.x - viewport.width / 2)),
        y: max(0, min(canvas.height + 30 - viewport.height, pos.y - viewport.height / 2)))
    }
  }

  private func size(_ pair: PicturePair, _ w: CGFloat, _ h: CGFloat) -> CGSize {
    let factor = max(0.001, min(w / CGFloat(pair.width), h / CGFloat(pair.height)))
    return CGSize(width: CGFloat(pair.width) * factor, height: CGFloat(pair.height) * factor)
  }

  @ViewBuilder private func presentation(_ pair: PicturePair, area: CGSize, exact: CGSize? = nil)
    -> some View
  {
    let separate = pair.both && m.imageMode == .sideBySide
    let canvas =
      exact ?? size(pair, separate ? (area.width - 22) / 2 : area.width, area.height - 31)
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      if separate, let a = pair.old, let b = pair.new {
        HStack(spacing: 22) {
          version(a, before: true, pair: pair, canvas: canvas)
          version(b, before: false, pair: pair, canvas: canvas)
        }
      } else if let a = pair.old, let b = pair.new {
        if prepared.placing {
          version(b, before: false, pair: pair, canvas: canvas)
        } else {
          HStack {
            caption(a, before: true)
            Spacer(minLength: 8)
            caption(b, before: false)
          }.frame(width: max(canvas.width, min(area.width, 300))).padding(.bottom, 9)
          if m.imageMode == .difference {
            ZStack {
              plane(a, pair, canvas).brightness(-0.15)
              plane(b, pair, canvas).brightness(-0.15).opacity(0.5)
              if let difference {
                Image(decorative: difference.layer, scale: 1).resizable().interpolation(.none)
                  .frame(width: canvas.width, height: canvas.height).opacity(m.highlightOpacity)
              } else if comparisonError == nil {
                ProgressView().controlSize(.small)
              }
            }.modifier(PhotoSurface())
              .overlay(alignment: .topLeading) { points(pair, canvas) }
          } else {
            wipe(a, b, pair, canvas)
              .overlay(alignment: .topLeading) {
                points(pair, canvas, from: m.dividerPosition * canvas.width)
              }
          }
        }
      } else if let one = pair.new ?? pair.old {
        version(one, before: pair.new == nil, pair: pair, canvas: canvas)
      }
      Spacer(minLength: 0)
    }.frame(width: area.width, height: area.height)
  }

  private func differenceControls(_ pair: PicturePair) -> some View {
    let summary = HStack(spacing: 9) {
      if let result = difference {
        let labels = pair.differenceLabels(for: result)
        Circle().fill(Color(red: 1, green: 0.215, blue: 0.475)).frame(width: 8, height: 8)
        Text(labels.summary).monospacedDigit().help(labels.detail)
      }
    }
    let highlight = HStack(spacing: 9) {
      Text("Подсветка").accessibilityHidden(true)
      Slider(value: $m.highlightOpacity, in: 0...1)
        .controlSize(.small).frame(maxWidth: 125).accessibilityLabel("Непрозрачность подсветки")
        .help("Непрозрачность подсветки различий")
    }
    return ViewThatFits(in: .horizontal) {
      HStack {
        summary
        Spacer(minLength: 12)
        highlight
      }.padding(.top, 15)
      VStack(spacing: 4) {
        summary
        highlight
      }.padding(.top, 9)
    }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: 540)
  }

  private func version(_ picture: DiffsideCore.PreviewImage, before: Bool, pair: PicturePair, canvas: CGSize)
    -> some View
  {
    VStack(spacing: 9) {
      caption(picture, before: before)
      plane(picture, pair, canvas).modifier(PhotoSurface())
        .overlay(alignment: .topLeading) {
          if !before { points(pair, canvas) }
        }
    }
  }

  @ViewBuilder private func points(_ pair: PicturePair, _ canvas: CGSize, from x: CGFloat = 0)
    -> some View
  {
    if let new = pair.new {
      ImagePins(
        m: m, prepared: prepared, picture: new, size: pair.drawnSize(of: new, in: canvas), from: x)
    }
  }

  private func caption(_ picture: DiffsideCore.PreviewImage, before: Bool) -> some View {
    HStack(spacing: 6) {
      Text(before ? String(localized: "До") : String(localized: "После")).fontWeight(.semibold)
      Text(picture.dimensions).foregroundStyle(.secondary).font(.caption).monospacedDigit()
    }.lineLimit(1).font(.callout)
  }

  private func plane(_ picture: DiffsideCore.PreviewImage, _ pair: PicturePair, _ size: CGSize) -> some View {
    let drawn = pair.drawnSize(of: picture, in: size)
    return Image(decorative: picture.image, scale: 1)
      .resizable().interpolation(.high)
      .frame(width: drawn.width, height: drawn.height)
      .frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  private func wipe(_ a: DiffsideCore.PreviewImage, _ b: DiffsideCore.PreviewImage, _ pair: PicturePair, _ size: CGSize) -> some View {
    let x = size.width * m.dividerPosition
    return ZStack {
      plane(a, pair, size).mask(alignment: .leading) { Rectangle().frame(width: x) }
      plane(b, pair, size).mask(alignment: .trailing) { Rectangle().frame(width: size.width - x) }
    }
    .modifier(PhotoSurface())
    .overlay {
      ZStack {
        Rectangle().fill(.white).frame(width: 2, height: size.height)
          .shadow(color: .black.opacity(0.55), radius: 2)
        Image(systemName: "chevron.left.chevron.right").font(.system(size: 12, weight: .bold))
          .foregroundStyle(.black).frame(width: 32, height: 32).background(.white, in: Circle())
          .shadow(color: .black.opacity(0.38), radius: 4, y: 1)
      }.position(x: x, y: size.height / 2)
    }
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0).onChanged {
        m.dividerPosition = min(1, max(0, $0.location.x / size.width))
      }
    )
    .onTapGesture(count: 2) { m.dividerPosition = 0.5 }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Граница между изображениями «До» и «После»")
    .accessibilityValue("Видимая часть исходного изображения — \(Int(m.dividerPosition * 100)) %.")
    .accessibilityAdjustableAction { direction in
      m.dividerPosition = max(
        0, min(1, m.dividerPosition + (direction == .increment ? 0.05 : -0.05)))
    }
  }
}

private struct ImageViewport<Content: View>: View {
  @Binding var offset: CGPoint
  let size: CGSize
  @ViewBuilder let content: () -> Content
  @State private var position = ScrollPosition(point: .zero)
  @State private var tracking = false
  var body: some View {
    ScrollView([.horizontal, .vertical]) {
      content().frame(minWidth: size.width, minHeight: size.height)
    }
    .scrollPosition($position)
    .frame(width: size.width, height: size.height)
    .onScrollPhaseChange { _, phase in tracking = phase != .idle && phase != .animating }
    .onScrollGeometryChange(for: CGPoint.self) {
      $0.contentOffset
    } action: { _, value in
      if tracking && value != offset { offset = value }
    }
    .onChange(of: offset, initial: true) { _, point in
      if !tracking { position.scrollTo(point: point) }
    }
  }
}

private struct PhotoSurface: ViewModifier {
  func body(content: Content) -> some View {
    content.background {
      Canvas { context, size in
        let box = CGRect(origin: .zero, size: size)
        context.fill(Path(box), with: .color(Color(nsColor: .windowBackgroundColor)))
        guard size.width * size.height <= 6_000_000 else { return }
        for y in stride(from: 0, to: Int(size.height) + 1, by: 10) {
          for x in stride(from: (y / 10) % 2 * 10, to: Int(size.width) + 1, by: 20) {
            context.fill(
              Path(CGRect(x: x, y: y, width: 10, height: 10)), with: .color(.primary.opacity(0.055))
            )
          }
        }
      }
    }.overlay(Rectangle().strokeBorder(.primary.opacity(0.14), lineWidth: 1))
      .shadow(color: .black.opacity(0.17), radius: 6, y: 3)
  }
}
