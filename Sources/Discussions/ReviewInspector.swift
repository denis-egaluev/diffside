import DiffsideCore
import SwiftUI

struct ReviewToggle: View {
  let board: Discussions
  var body: some View {
    Button {
      board.visible.toggle()
    } label: {
      HStack(spacing: 4) {
        Image(
          systemName: board.visible
            ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
        if board.openCount > 0 { Text("\(board.openCount)").monospacedDigit() }
        if !board.unread.isEmpty {
          Circle().fill(Color.accentColor).frame(width: 7, height: 7)
        }
      }
    }
    .accessibilityIdentifier("review.toggle")
    .accessibilityLabel("Ревью")
    .accessibilityValue("Открытых обсуждений — \(board.openCount). С новыми ответами — \(board.unread.count).")
    .help("Ревью  ⌥⌘R")
  }
}

struct ReviewInspector: View {
  let m: Review
  @Bindable var board: Discussions
  @State private var comparing: ReviewThread?

  private var list: [ReviewThread] {
    board.filteredThreads
  }

  private var privateDrafts: [EditorDraft] {
    guard !board.showClosed, board.filter == .drafts else { return [] }
    return board.otherDrafts
  }

  private func count(_ filter: ReviewFilter) -> Int {
    switch filter {
    case .all: return board.openCount
    case .waiting: return board.threads.filter(\.needsReply).count
    case .new: return board.unread.count
    case .drafts: return board.drafts + board.otherDrafts.count
    }
  }

  private var filters: some View {
    HStack {
      Menu {
        ForEach(ReviewFilter.allCases, id: \.self) { filter in
          if filter == .all || count(filter) > 0 || filter == board.filter {
            Button {
              board.filter = filter
            } label: {
              let title = filter.title + " · " + String(count(filter))
              if filter == board.filter {
                Label(title, systemImage: "checkmark")
              } else {
                Text(title)
              }
            }
          }
        }
      } label: {
        Label(
          board.filter.title + " · " + String(count(board.filter)),
          systemImage: "line.3.horizontal.decrease.circle")
      }.menuStyle(.borderlessButton).fixedSize()
      Spacer()
      if count(.drafts) > 0 && board.filter != .drafts {
        Button {
          board.filter = .drafts
        } label: {
          Label(String(count(.drafts)), systemImage: "square.and.pencil")
        }
        .help("Мои черновики")
      }
      if !board.unread.isEmpty {
        Button(action: m.nextReply) {
          Label(String(board.unread.count), systemImage: "arrowshape.turn.up.left.fill")
        }.help("Следующий непрочитанный ответ  ⌥⌘J").disabled(board.hasText)
      }
      Menu {
        Button("Свернуть все обсуждения") { board.foldAll(true) }
        Button("Развернуть все обсуждения") { board.foldAll(false) }
      } label: {
        Image(systemName: "ellipsis.circle")
      }
      .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().accessibilityLabel(
        "Действия с обсуждениями")
    }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.bottom, 8)
  }

  private func resumeDraft(_ draft: EditorDraft) {
    if let owner = m.tabs?.items.first(where: { $0.discussions.editingID == draft.id }) {
      m.tabs?.activate(owner) { owner.discussions.visible = true }
      return
    }
    board.restoreDraft(draft)
    if let idx = m.files.firstIndex(where: { $0.path == draft.anchor.path }) {
      m.select(idx)
    }
  }

  private func row(_ draft: EditorDraft) -> some View {
    Button {
      resumeDraft(draft)
    } label: {
      VStack(alignment: .leading, spacing: 5) {
        locationTitle(draft.anchor).lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
        Label(draft.thread == nil ? String(localized: "Черновик") : String(localized: "Черновик ответа"), systemImage: "pencil")
          .foregroundStyle(.orange).font(.caption)
        Text(verbatim: draft.text).lineLimit(3).multilineTextAlignment(.leading)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(board.hasText)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        if board.panelAnchor != nil || board.panelThread != nil {
          Button {
            board.reset()
          } label: {
            Image(systemName: "chevron.left")
          }
          .help("К списку обсуждений")
          .disabled(board.hasText)
        }
        Text(
          board.panelAnchor != nil
            ? String(localized: "Новый комментарий") : board.panelThread != nil ? String(localized: "Обсуждение") : String(localized: "Ревью")
        )
        .font(.headline)
        Spacer()
        if board.panelThread == nil && board.panelAnchor == nil {
          Button {
            m.newComment()
          } label: {
            Image(systemName: "square.and.pencil")
          }
          .help(m.hasPicture ? String(localized: "Комментарий к изображению  ⇧⌘M") : String(localized: "Комментарий к файлу  ⇧⌘M"))
          .disabled(m.current == nil || m.pending != nil)
        }
        Button {
          board.showGuide.toggle()
        } label: {
          Image(systemName: "questionmark.circle")
        }
        .help("Как обсуждать изменения с агентом")
        .popover(isPresented: $board.showGuide) { guide }
        Button {
          board.visible = false
        } label: {
          Image(systemName: "sidebar.right")
        }
        .help("Скрыть панель ревью  ⌥⌘R")
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 12).frame(height: 34)
      Divider()
      if m.busy {
        Spacer()
        ProgressView().controlSize(.small)
        Spacer()
      } else if m.diff == nil {
        ContentUnavailableView(
          "Нет открытого сравнения", systemImage: "arrow.left.arrow.right",
          description: Text("Откройте репозиторий, чтобы увидеть обсуждения."))
      } else if let anchor = board.panelAnchor {
        location(anchor)
        DiscussionEditor(board: board, thread: nil).padding(12)
        Spacer(minLength: 0)
      } else if let thread = board.panelThread {
        detail(thread)
      } else {
        threadList
      }
      if let message = board.error ?? board.notice {
        HStack(alignment: .top) {
          Image(systemName: board.error == nil ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(board.error == nil ? Color.accentColor : Color.orange)
          Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Button {
            board.error = nil
            board.notice = nil
          } label: {
            Image(systemName: "xmark")
          }
          .buttonStyle(.plain)
        }.padding(12)
      }
      if m.diff != nil && board.panelAnchor == nil && board.panelThread == nil
        && (board.openCount > 0 || count(.drafts) > 0)
      {
        footer
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .sheet(item: $comparing) { thread in RevisionSheet(m: m, thread: thread) }
    .onChange(of: board.visible) { _, visible in
      if visible { Task { await board.sync() } }
    }
  }

  private var guide: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Ревью с агентом").font(.headline)
      Text(
        "1. Выберите номер строки или проведите по нескольким строкам. Для изображения выберите «Точка или область». Для всего файла нажмите ⇧⌘M."
      )
      Text(
        "2. Нажмите «Опубликовать» или ⌘↩. Черновики видны только вам."
      )
      Text(
        "3. Напишите агенту в чате «Проверь мои комментарии» или «Следи за новыми комментариями в этой ветке»."
      )
      Text(
        "Ответ появится в обсуждении. После исправления выберите «Отметить как решённое»."
      )
      Text(
        "Клиент, подключённый через MCP, видит опубликованные обсуждения, пути к файлам, версии, выделенные строки и координаты на изображениях. Diffside не запускает агента самостоятельно."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(width: 275, alignment: .leading).padding(16)
  }

  private var threadList: some View {
    VStack(spacing: 0) {
      Picker("Обсуждения", selection: $board.showClosed) {
        Text("Открытые · \(board.openCount)").tag(false)
        Text("Решённые · \(board.threads.filter(\.resolved).count)").tag(true)
      }
      .pickerStyle(.segmented).labelsHidden().padding(10)
      if !board.showClosed { filters }
      if list.isEmpty && privateDrafts.isEmpty {
        if !board.showClosed && board.filter != .all {
          Spacer()
          Text("Подходящих обсуждений нет").foregroundStyle(.secondary)
          Button("Все обсуждения") { board.filter = .all }.padding(8)
          Spacer()
        } else {
          Spacer()
          VStack(spacing: 10) {
            Image(systemName: board.showClosed ? "checkmark.circle" : "text.bubble")
              .font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
            Text(board.showClosed ? String(localized: "Нет решённых обсуждений") : String(localized: "Нет открытых обсуждений"))
              .font(.headline)
            if !board.showClosed {
              Text(
                m.hasPicture
                  ? (m.preview?.newImage == nil
                    ? String(localized: "Нажмите ⇧⌘M, чтобы обсудить удаление изображения.")
                    : String(localized: "Нажмите «Точка или область», чтобы отметить место на новом изображении. Для комментария ко всему изображению нажмите ⇧⌘M."))
                  : String(localized: "Нажмите на номер строки, чтобы её обсудить. Для комментария ко всему файлу нажмите ⇧⌘M.")
              )
              .multilineTextAlignment(.center).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              Button(m.hasPicture ? String(localized: "Комментарий к изображению целиком") : String(localized: "Комментарий к файлу")) { m.newComment() }
                .disabled(m.current == nil || m.pending != nil)
            }
          }.padding(20)
          Spacer()
        }
      } else {
        ScrollViewReader { reader in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(privateDrafts) { draft in
                row(draft)
                Divider()
              }
              ForEach(list) { thread in
                Button {
                  if board.filter == .new { board.filter = .all }
                  m.openThread(thread)
                } label: {
                  VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                      if board.unread.contains(thread.id) {
                        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                      }
                      locationTitle(thread.anchor).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                      Spacer(minLength: 4)
                      if !thread.published {
                        Text("Черновик").font(.caption).foregroundStyle(.orange)
                      } else if thread.resolved {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green)
                      } else {
                        Label("\(thread.messages.count)", systemImage: "bubble.left")
                          .font(.caption).foregroundStyle(.secondary)
                      }
                    }
                    if !m.matches(thread.anchor) {
                      Label("Предыдущая версия", systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    imageScope(thread.anchor)
                    if let first = thread.messages.first, first.author == .agent || board.reviewer != nil {
                      MessageAuthor(message: first, profile: board.reviewer, compact: true)
                        .font(.caption)
                    }
                    Text(verbatim: thread.messages.first?.body ?? "").lineLimit(3)
                      .multilineTextAlignment(.leading)
                    if thread.resolved {
                      Text("Решено").font(.caption).foregroundStyle(.green)
                    } else if thread.reopened == true {
                      Text("Открыто снова").font(.caption).foregroundStyle(.secondary)
                    } else if thread.messages.count > 1, let last = thread.messages.last,
                      last.author == .agent
                    {
                      HStack(spacing: 5) {
                        Image(systemName: "arrowshape.turn.up.left").foregroundStyle(
                          Color.accentColor
                        )
                        .accessibilityLabel("Ответ")
                        MessageAuthor(message: last, compact: true)
                      }.font(.caption)
                    }
                  }
                  .padding(.horizontal, 14).padding(.vertical, 11)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
                }.buttonStyle(.plain).help(thread.anchor.path)
                  .background(
                    board.focusedThread == thread.id ? Color.accentColor.opacity(0.14) : Color.clear
                  )
                  .id(thread.id)
                  .contextMenu { RemoveDiscussion(board: board, thread: thread) }
                Divider().padding(.leading, 14)
              }
            }
          }
          .onChange(of: board.focusedThread, initial: true) { _, id in
            if let id { reader.scrollTo(id) }
          }
        }
      }
    }
  }

  @ViewBuilder private func imageScope(_ anchor: ReviewAnchor) -> some View {
    if let scope = anchor.imageScope {
      Label(
        scope,
        systemImage: anchor.imagePoint == nil
          ? "photo" : anchor.imagePoint?.areaWidth != nil ? "rectangle.dashed" : "scope"
      )
      .font(.callout).monospacedDigit().foregroundStyle(.secondary)
    }
  }

  private func locationTitle(_ anchor: ReviewAnchor) -> Text {
    var title = AttributedString(anchor.label)
    if anchor.line != nil, let range = title.range(of: anchor.lineLabel, options: .backwards) {
      title[range].foregroundColor = anchor.side == .old ? Color.red : Color.green
    }
    return Text(title)
  }

  private func location(_ anchor: ReviewAnchor) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        locationTitle(anchor).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
        Spacer()
        if let active = board.panelThread {
          Button {
            m.openThread(active)
          } label: {
            Image(systemName: "scope")
          }
          .buttonStyle(.borderless).help("Перейти к месту обсуждения")
        }
      }
      imageScope(anchor)
      if let point = anchor.imagePoint {
        Text("\(point.width) × \(point.height) пикселей · координаты от левого верхнего угла")
          .font(.caption).foregroundStyle(.secondary)
      }
      Text(anchor.side == .old ? anchor.before : anchor.path)
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
        .truncationMode(.middle)
      if let excerpt = anchor.excerpt {
        Text(verbatim: excerpt).font(.system(.caption, design: .monospaced))
          .lineLimit(4).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(8)
          .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
      }
      if !m.matches(anchor) {
        if let thread = board.panelThread {
          Button("Сравнить версии", systemImage: "rectangle.split.2x1") {
            comparing = thread
          }.disabled(m.pending != nil)
        }
        Label(
          anchor.imageScope == nil
            ? String(localized: "Файл изменился или скрыт фильтром. Показан фрагмент на момент комментария.")
            : String(localized: "Изображение изменилось или скрыто фильтрами."), systemImage: "clock"
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }.padding(12)
  }

  @ViewBuilder private func detail(_ thread: ReviewThread) -> some View {
    location(thread.anchor)
    Divider()
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 15) {
          ForEach(thread.messages) { message in
            DiscussionMessage(board: board, thread: thread, message: message).id(message.id)
          }
        }.padding(12)
      }
      .onChange(of: thread.messages.last?.id, initial: true) { _, id in
        if let id { reader.scrollTo(id, anchor: .bottom) }
      }
    }
    if !thread.published {
      if board.editing {
        DiscussionEditor(board: board, thread: thread).padding(12)
      } else {
        VStack(spacing: 12) {
          HStack {
            Button("Удалить", role: .destructive) {
              board.deletion = ReviewDeletion(thread: thread, message: nil)
            }
            Spacer()
            Button("Изменить черновик") { board.editDraft(thread) }
          }
          Button("Опубликовать") { Task { await board.apply(.publish, to: thread) } }
            .buttonStyle(.borderedProminent)
        }.padding(12)
      }
    } else {
      HStack {
        ResolutionButton(board: board, thread: thread)
        Spacer()
      }.padding(.horizontal, 12).padding(.vertical, 6)
      if !thread.resolved {
        DiscussionEditor(board: board, thread: thread).padding(12)
      }
    }
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 9) {
      Divider()
      HStack(alignment: .top, spacing: 7) {
        Image(systemName: "terminal").foregroundStyle(.secondary)
        Text(
          board.filter == .drafts || board.openCount == 0
            ? String(localized: "Черновики видны только вам.")
            : String(localized: "Напишите агенту в чате «Следи за новыми комментариями в этой ветке».")
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }.padding(.horizontal, 12).padding(.bottom, 10)
    }
  }
}
