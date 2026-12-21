import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S01: the journal. Newest brews first under their month, as cups on a shelf or as cards,
/// searchable, filterable by method, bean, grinder and favorite status, with the layout, filter
/// and order remembered. Delete is in a brew's menu (a swipe on a card, or a VoiceOver action)
/// followed by an Undo toast: the brew is only removed from the store once the toast times out
/// or the screen is left.
struct JournalListView: View {
  let router: AppRouter

  @Environment(\.modelContext) private var context
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dts
  @Query(sort: \Brew.date, order: .reverse) private var brews: [Brew]
  @Query(sort: \BrewMethod.sortOrder) private var methods: [BrewMethod]
  @State private var search = ""
  /// Handed to the cups, so "Today" moves on overnight.
  @State private var today = Date.now
  @State private var pendingDelete: UUID?
  /// An Unsaved Brew discarded and waiting out the same Undo window; its file goes after.
  @State private var pendingDiscard: SavedDraft?
  @State private var deleteTimer: Task<Void, Never>?
  @State private var deleteError: String?
  @State private var showImport = false
  /// The past brew "Ask AI for Next Cup" is working on.
  @State private var askingNextCup: Brew?
  /// Brews started or edited and left without saving, read from the draft files.
  @State private var unsaved: [SavedDraft] = []
  @AppStorage(JournalStorage.methodKey) private var methodFilter = ""
  @AppStorage(JournalStorage.beanKey) private var beanFilter = ""
  @AppStorage(JournalStorage.grinderKey) private var grinderFilter = ""
  @AppStorage(JournalStorage.favoritesKey) private var favoritesOnly = false
  @State private var showPending = false
  @AppStorage(JournalStorage.sortKey) private var sortChoice = JournalSort.newest.rawValue
  @AppStorage(JournalStorage.layoutKey) private var layout = JournalLayout.shelf
  @AppStorage(GettingStartedCard.dismissedKey) private var gettingStartedDismissed = false
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue

  private static let undoSeconds = 6

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  /// Every saved brew except the one waiting out its Undo window.
  private var logged: [Brew] {
    guard let pendingDelete else { return brews }
    return brews.filter { $0.id != pendingDelete }
  }

  /// A remembered method, grinder or bean that no longer exists is ignored, so an old
  /// choice can never leave the journal looking empty.
  private func filter(beanNames: [String], grinders: [Grinder]) -> JournalFilter {
    let methodID = UUID(uuidString: methodFilter)
    let grinderID = UUID(uuidString: grinderFilter)
    return JournalFilter(
      search: search,
      methodID: methods.contains { $0.id == methodID } ? methodID : nil,
      beanName: beanNames.contains(beanFilter) ? beanFilter : nil,
      grinderID: grinders.contains { $0.id == grinderID } ? grinderID : nil,
      favoritesOnly: favoritesOnly,
      sort: JournalSort(rawValue: sortChoice) ?? .newest)
  }

  var body: some View {
    // Computed once per update: each pass walks every brew and its beans.
    let logged = self.logged
    let beanNames = Set(logged.lazy.flatMap(\.beanNames)).sorted()
    let grinders = Set(logged.compactMap(\.grinder)).sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    let filter = filter(beanNames: beanNames, grinders: grinders)
    let shown = filter.apply(to: logged, alreadyNewestFirst: true)
    Group {
      if logged.isEmpty {
        ScrollView {
          if !unsaved.isEmpty {
            LazyVStack(alignment: .leading, spacing: DS.Space.sm) {
              unsavedHeader
              ForEach(unsaved) { entry in
                unsavedCard(entry)
              }
            }
          }
          if gettingStartedDismissed {
            EmptyState(
              title: "No brews yet",
              message: "Log a brew and it will be listed here, newest first.",
              actionTitle: "Log a brew", action: { router.open(.newBrew) })
            importButton
          } else {
            GettingStartedCard(
              logBrew: { router.open(.newBrew) }, importPage: { showImport = true })
          }
        }
      } else {
        list(shown, logged: logged, sort: filter.sort)
      }
    }
    .background(DS.bg)
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        CollectionHeader(
          title: "Journal", id: "journal", searchPrompt: "Search brews", search: $search,
          canSearch: !logged.isEmpty
        ) { addButton }
        if !logged.isEmpty { controls(filter, beanNames: beanNames, grinders: grinders) }
      }
      .background(DS.bg)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { toast }
    // The page draws its own title, search and buttons, so the bar would only be an empty strip.
    .navigationTitle("Journal")
    .toolbar(.hidden, for: .navigationBar)
    .scrollDismissesKeyboard(.immediately)
    // A marker, not an identifier on the list: that would replace the
    // identifiers of the rows inside it.
    .background {
      Color.clear.accessibilityElement().accessibilityIdentifier("tab.root.journal")
    }
    .sheet(isPresented: $showImport) {
      PaperImportView(context: context) { showImport = false }
    }
    .sheet(item: $askingNextCup) { brew in
      NextCupAIView(brew: brew) { askingNextCup = nil }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active {
        commitPendingDelete()
      } else {
        today = .now
        loadUnsaved()
      }
    }
    .onDayChange { today = .now }
    .onAppear(perform: loadUnsaved)
    .onReceive(NotificationCenter.default.publisher(for: DraftStore.didChange)) { _ in
      loadUnsaved()
    }
    .onChange(of: brews.count) { _, _ in loadUnsaved() }
    .onDisappear { commitPendingDelete() }
  }

  private var addButton: some View {
    // A tap logs a brew at once; holding opens the other ways to add one.
    Menu {
      Button("Log a brew", systemImage: "plus") { router.open(.newBrew) }
      Button("Import a journal page", systemImage: "doc.text.viewfinder") { showImport = true }
        .accessibilityIdentifier("journal.import.menu")
    } label: {
      CollectionAddLabel()
    } primaryAction: {
      router.open(.newBrew)
    }
    .accessibilityLabel("Log a brew")
    .accessibilityHint("Hold for more ways to add a brew")
    .accessibilityAction(named: "Import a journal page") { showImport = true }
    .accessibilityIdentifier("journal.add")
  }

  // MARK: List

  @ViewBuilder private func list(_ shown: [Brew], logged: [Brew], sort: JournalSort) -> some View {
    let sections = JournalSection.sections(shown, sort: sort, now: today)
    switch layout {
    case .shelf:
      // Not a List: its rows bring up one menu each, and here every cup has its own.
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          lead(shown, logged: logged)
          ForEach(sections) { section in
            heading(section)
            shelves(section)
          }
          importButton
        }
      }
    case .list:
      List {
        lead(shown, logged: logged)
        ForEach(sections) { section in
          heading(section)
          ForEach(section.brews) { card($0) }
        }
        importButton
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .environment(\.defaultMinListRowHeight, DS.Size.minTap)
    }
  }

  /// What comes before the past brews, on the shelf and in the list: a problem, brews to
  /// finish, the last comparison, and cups to taste. Rows pad themselves, so both agree.
  @ViewBuilder private func lead(_ shown: [Brew], logged: [Brew]) -> some View {
    let featured = logged.first.flatMap { TodayCard.applies(to: $0) ? $0 : nil }
    let pending = JournalFilter.pendingTastings(in: logged, featuredID: featured?.id)
    Group {
      if let deleteError {
        StateBanner(kind: .error, message: deleteError, actionTitle: "Dismiss") {
          self.deleteError = nil
        }
        .accessibilityIdentifier("journal.error")
        .listRowInsets(EdgeInsets())
        .listRowBackground(DS.bg)
      }
      // Unsaved brews lead the journal: they still need finishing, so they sit above the
      // cards and the past brews. Once saved, a brew joins its month in date order.
      if !unsaved.isEmpty {
        unsavedHeader
          .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
      }
      ForEach(unsaved) { entry in
        unsavedCard(entry)
          .padding(.vertical, DS.Space.xs)
          .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) { discardButton(entry) }
      }
      if let id = router.comparisonID {
        RecentComparison(id: id)
          .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
          .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(DS.bg)
      }
      if let last = featured {
        TodayCard(brew: last) { router.open(.taste(last.id)) }
          .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
          .listRowInsets(EdgeInsets())
          .listRowBackground(DS.bg)
          .listRowSeparator(.hidden)
      }
      if !pending.isEmpty {
        pendingSection(pending)
      }
      if DS.isBloom, let last = logged.first, featured == nil, !shown.isEmpty {
        LastCupCard(
          brew: last, brewedDays: LastCupCard.brewedDays(logged),
          brewAgain: { brewAgain(last) }, quickLog: { router.open(.newBrew) }
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(DS.bg)
        .listRowSeparator(.hidden)
      }
      if shown.isEmpty {
        EmptyState(
          title: "No matches", message: "No brew matches. Try fewer words or clear the filters.",
          actionTitle: "Clear filters", action: clearFilters
        )
        .listRowBackground(DS.bg).listRowSeparator(.hidden)
      }
    }
  }

  private func heading(_ section: JournalSection) -> some View {
    CollectionHeading(section.title)
      .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.md)
      .padding(.bottom, DS.Space.xs)
      .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
      .accessibilityIdentifier("journal.past")
  }

  /// Holding the plus offers this too; here it can be seen.
  private var importButton: some View {
    Button("Import a journal page", systemImage: "doc.viewfinder") { showImport = true }
      .font(.subheadline.weight(.semibold)).foregroundStyle(DS.accent)
      .frame(maxWidth: .infinity, minHeight: DS.Size.minTap)
      .buttonStyle(PressableStyle())
      .padding(.vertical, DS.Space.sm)
      .listRowBackground(DS.bg).listRowSeparator(.hidden)
      .accessibilityIdentifier("journal.scan")
  }

  /// Three cups to a shelf, two at the accessibility text sizes.
  private func shelves(_ section: JournalSection) -> some View {
    let count = dts.isAccessibilitySize ? 2 : 3
    return ForEach(Array(section.shelves(of: count).enumerated()), id: \.offset) { _, shelf in
      HStack(alignment: .top, spacing: 0) {
        ForEach(shelf) { brew in
          brewActions(brew) {
            Button {
              let link: DeepLink = brew.isRated ? .brew(brew.id) : .taste(brew.id)
              // A second quick tap lands before the push and must not open it twice.
              if router.journalPath.last != link { router.journalPath.append(link) }
            } label: {
              ShelfCell(brew: brew, today: today)
            }
            .buttonStyle(PressableStyle())
          }
          .accessibilityIdentifier("journal.row.\(brew.id.uuidString)")
        }
        // The shelf runs on under the places still free.
        ForEach(shelf.count..<count, id: \.self) { _ in ShelfCell.Empty() }
      }
      .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
    }
  }

  private func card(_ brew: Brew) -> some View {
    brewActions(brew) {
      NavigationLink(value: DeepLink.brew(brew.id)) {
        BrewRow(brew: brew, units: units)
      }
    }
    // Each brew is its own soft card, spaced from the next, with no rule between. The
    // wider trailing inset keeps the row's chevron inside the card.
    .listRowInsets(
      EdgeInsets(
        top: DS.Space.xs, leading: DS.Space.lg, bottom: DS.Space.xs,
        trailing: DS.Space.lg + DS.Space.md)
    )
    .listRowBackground(
      RoundedRectangle(cornerRadius: max(DS.radius, 18), style: .continuous).fill(DS.paper)
        .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.xs)
    )
    .listRowSeparator(.hidden)
    .swipeActions(edge: .leading, allowsFullSwipe: true) {
      Button {
        brewAgain(brew)
      } label: {
        Label("Brew again", systemImage: "arrow.counterclockwise")
      }
      .tint(DS.ink)
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      Button(role: .destructive) {
        delete(brew)
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
    .accessibilityIdentifier("journal.row.\(brew.id.uuidString)")
  }

  /// A brew's long-press menu and VoiceOver actions, the same on its cup and on its card.
  private func brewActions(_ brew: Brew, @ViewBuilder on content: () -> some View) -> some View {
    content()
      .contextMenu {
        Button {
          toggleFavorite(brew)
        } label: {
          Label(
            brew.isFavorite ? "Unfavorite" : "Favorite",
            systemImage: brew.isFavorite ? "star.slash" : "star")
        }
        .accessibilityIdentifier("journal.favorite")
        if let action = BrewRecipeAction(brew) {
          Button {
            perform(action, on: brew)
          } label: {
            Label(action.title, systemImage: action.symbol)
          }
          .accessibilityIdentifier(action.identifier)
        }
        Button {
          brewAgain(brew)
        } label: {
          Label("Brew again", systemImage: "arrow.counterclockwise")
        }
        Button {
          askingNextCup = brew
        } label: {
          Label("Ask AI for Next Cup", systemImage: "sparkles")
        }
        .accessibilityIdentifier("journal.askNextCup")
        Button {
          router.journalPath.append(.brew(brew.id))
        } label: {
          Label("Edit", systemImage: "pencil")
        }
        Button(role: .destructive) {
          delete(brew)
        } label: {
          Label("Delete", systemImage: "trash")
        }
      }
      .accessibilityAction(named: brew.isFavorite ? "Unfavorite" : "Favorite") {
        toggleFavorite(brew)
      }
      .accessibilityActions {
        if let action = BrewRecipeAction(brew) {
          Button(action.title) { perform(action, on: brew) }
        }
      }
      .accessibilityAction(named: "Brew again") { brewAgain(brew) }
      .accessibilityAction(named: "Ask AI for Next Cup") { askingNextCup = brew }
      .accessibilityAction(named: "Edit") { router.journalPath.append(.brew(brew.id)) }
      .accessibilityAction(named: "Delete") { delete(brew) }
  }

  // MARK: Pending tastings

  /// A row that opens and closes the ones under it, each a row of its own so a long list of
  /// imported brews is built as it scrolls in.
  @ViewBuilder private func pendingSection(_ pending: [Brew]) -> some View {
    Button {
      withAnimation(DS.Motion.enter(reduceMotion)) { showPending.toggle() }
    } label: {
      HStack {
        Label("Pending tastings · \(pending.count)", systemImage: "cup.and.saucer")
          .font(.body.weight(.semibold)).foregroundStyle(DS.ink)
        Spacer(minLength: DS.Space.sm)
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
          .foregroundStyle(DS.accent).rotationEffect(.degrees(showPending ? 90 : 0))
          .accessibilityHidden(true)
      }
      .frame(minHeight: DS.Size.minTap).contentShape(Rectangle())
    }
    .buttonStyle(PressableStyle())
    .accessibilityValue(showPending ? "Expanded" : "Collapsed")
    .accessibilityIdentifier("journal.pendingTastings")
    .padding(.horizontal, DS.Space.lg)
    .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
    if showPending {
      ForEach(pending) { brew in
        Button {
          router.open(.taste(brew.id))
        } label: {
          let bean = brew.beanNames.first
          let method = brew.method?.name
          let date = brew.date.formatted(date: .abbreviated, time: .shortened)
          VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(bean ?? method ?? "Brew")
              .font(.body.weight(.semibold)).foregroundStyle(DS.ink)
            Text(bean == nil ? date : (method.map { "\($0) · " } ?? "") + date)
              .font(.subheadline).foregroundStyle(DS.ink2)
          }
          .padding(.vertical, DS.Space.sm)
          .frame(maxWidth: .infinity, minHeight: DS.Size.minTap, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint("Opens this brew for tasting")
        .accessibilityIdentifier("journal.taste.\(brew.id)")
        .padding(.horizontal, DS.Space.lg)
        .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
      }
    }
  }

  // MARK: Filter bar

  /// Shelf or cards on the left; on the right the last brew again, and the filter, which names
  /// how many are on so a filtered journal never looks like missing brews.
  private func controls(_ active: JournalFilter, beanNames: [String], grinders: [Grinder])
    -> some View
  {
    let count = active.activeCount
    return HStack(spacing: DS.Space.sm) {
      Picker("Layout", selection: $layout) {
        ForEach(JournalLayout.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented).frame(width: 148)
      .accessibilityIdentifier("journal.layout")
      Spacer(minLength: 0)
      if let last = logged.first, count == 0, search.isEmpty,
        !DS.isBloom, !TodayCard.applies(to: last)
      {
        Button {
          brewAgain(last)
        } label: {
          ViewThatFits(in: .horizontal) {
            Label("Repeat last", systemImage: "arrow.counterclockwise")
              .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "arrow.counterclockwise")
          }
          .font(.subheadline.weight(.semibold))
          .frame(minWidth: DS.Size.minTap, minHeight: DS.Size.minTap)
        }
        .foregroundStyle(DS.signal)
        .accessibilityLabel("Repeat last")
        .accessibilityHint(last.beanNames.first ?? last.method?.name ?? "Latest brew")
        .accessibilityIdentifier("journal.repeatLast")
      }
      Menu {
        Toggle("Favorites only", systemImage: "star", isOn: $favoritesOnly)
          .accessibilityIdentifier("journal.filter.favorites")
        if !grinders.isEmpty {
          Menu("Grinder") {
            Picker("Grinder", selection: $grinderFilter) {
              Text("All grinders").tag("")
              ForEach(grinders) { grinder in
                Text(grinder.name).tag(grinder.id.uuidString)
              }
            }
            .pickerStyle(.inline)
          }
          .accessibilityIdentifier("journal.filter.grinder")
        }
        Menu("Method") {
          Button("All methods") { methodFilter = "" }
          ForEach(methods.filter { !$0.isHidden || $0.id == active.methodID }) { method in
            Button {
              methodFilter = method.id.uuidString
            } label: {
              if method.id == active.methodID {
                Label(method.name, systemImage: "checkmark")
              } else {
                Text(method.name)
              }
            }
          }
        }
        .accessibilityIdentifier("journal.filter.method")
        if !beanNames.isEmpty {
          Menu("Bean") {
            Button("All beans") { beanFilter = "" }
            ForEach(beanNames, id: \.self) { name in
              Button {
                beanFilter = name
              } label: {
                if name == active.beanName {
                  Label(name, systemImage: "checkmark")
                } else {
                  Text(name)
                }
              }
            }
          }
          .accessibilityIdentifier("journal.filter.bean")
        }
        Picker("Order", selection: $sortChoice) {
          ForEach(JournalSort.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .accessibilityIdentifier("journal.filter.order")
        if count > 0 {
          Button("Clear filters", systemImage: "xmark.circle", action: clearFilters)
        }
      } label: {
        CollectionFilterLabel(text: count > 0 ? "\(count) on" : nil)
      }
      .accessibilityLabel("Filter")
      .accessibilityValue(count > 0 ? "\(count) on, \(active.sort.title)" : active.sort.title)
      .accessibilityIdentifier("journal.filter")
    }
    .dynamicTypeSize(...DS.displayCap)
    .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.xs)
  }

  // MARK: Unsaved brews

  private var unsavedHeader: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("Unsaved Brews").font(.system(.title2, design: .serif, weight: .medium))
        .foregroundStyle(DS.ink).accessibilityAddTraits(.isHeader)
      Text("Started or changed, but not saved yet. Tap one to finish it.")
        .font(.subheadline).foregroundStyle(DS.ink2)
    }
    .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.lg)
    .accessibilityIdentifier("journal.unsaved")
  }

  private func unsavedCard(_ entry: SavedDraft) -> some View {
    Button {
      openUnsaved(entry)
    } label: {
      UnsavedBrewRow(entry: entry, methods: methods)
        .background(
          RoundedRectangle(cornerRadius: max(DS.radius, 18), style: .continuous).fill(DS.paper))
    }
    .buttonStyle(PressableStyle())
    .contextMenu { discardButton(entry) }
    .accessibilityAction(named: "Discard") { discard(entry) }
    .padding(.horizontal, DS.Space.lg)
  }

  private func discardButton(_ entry: SavedDraft) -> some View {
    Button(role: .destructive) {
      discard(entry)
    } label: {
      Label("Discard", systemImage: "trash")
    }
  }

  /// Reads the draft files. A draft for a brew that is gone, or one that holds
  /// nothing new, is left out.
  private func loadUnsaved() {
    let store = Store(context: context)
    unsaved = DraftStore.all().filter { entry in
      guard entry.id != pendingDiscard?.id else { return false }
      switch entry.kind {
      case .newBrew:
        return BrewFormModel.hasChanges(entry.draft, editing: nil, repeating: nil, store: store)
      case .editing(let id):
        guard let brew = try? store.find(Brew.self, id: id) else { return false }
        return BrewFormModel.hasChanges(entry.draft, editing: brew, repeating: nil, store: store)
      case .repeating(let id):
        guard let source = try? store.find(Brew.self, id: id) else { return false }
        return BrewFormModel.hasChanges(entry.draft, editing: nil, repeating: source, store: store)
      }
    }
  }

  private func openUnsaved(_ entry: SavedDraft) {
    router.journalPath.append(
      .unsaved(entry.store.fileURL.deletingPathExtension().lastPathComponent))
  }

  private func discard(_ entry: SavedDraft) {
    commitPendingDelete()
    Feedback.lift()
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
      pendingDiscard = entry
      loadUnsaved()
    }
    deleteTimer = Task {
      try? await Task.sleep(for: .seconds(Self.undoSeconds))
      guard !Task.isCancelled else { return }
      commitPendingDelete()
    }
  }

  private func toggleFavorite(_ brew: Brew) {
    var result: Result<Void, StoreError> = .success(())
    withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) {
      result = Store(context: context).toggleFavorite(brew)
    }
    if case .failure(.saveFailed(let message)) = result {
      Feedback.error()
      deleteError = "The favorite was not saved. \(message)"
    } else {
      Feedback.tap()
    }
  }

  private func perform(_ action: BrewRecipeAction, on brew: Brew) {
    if let failure = action.perform(
      on: brew, store: Store(context: context), reduceMotion: reduceMotion)
    {
      deleteError = failure
    }
  }

  private func brewAgain(_ brew: Brew) {
    if !router.brewAgain(brew, store: Store(context: context)) {
      router.journalPath.append(.brewAgain(brew.id))
    }
  }

  private func clearFilters() {
    search = ""
    methodFilter = ""
    beanFilter = ""
    grinderFilter = ""
    favoritesOnly = false
  }

  // MARK: Delete with Undo

  @ViewBuilder private var toast: some View {
    if pendingDelete != nil || pendingDiscard != nil {
      SteelToast(
        message: pendingDelete != nil ? "Brew deleted" : "Unsaved brew discarded",
        actionTitle: "Undo", action: undoDelete
      )
      .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.sm)
      .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      .accessibilityIdentifier("journal.toast")
    } else if let name = router.savedLater {
      // A brew from the timer saved to rate later: say where it went and offer it now.
      SteelToast(message: "Saved to Unsaved Brews", actionTitle: "Rate now") {
        router.savedLater = nil
        router.journalPath.append(.unsaved(name))
      }
      .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.sm)
      .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      .accessibilityIdentifier("journal.savedLater")
      .task {
        try? await Task.sleep(for: .seconds(Self.undoSeconds))
        // A cancelled wait (the view rebuilt as the tab switched) must not hide it at once.
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { router.savedLater = nil }
      }
    }
  }

  private func delete(_ brew: Brew) {
    commitPendingDelete()
    Feedback.lift()
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDelete = brew.id }
    deleteTimer = Task {
      try? await Task.sleep(for: .seconds(Self.undoSeconds))
      guard !Task.isCancelled else { return }
      commitPendingDelete()
    }
  }

  private func undoDelete() {
    deleteTimer?.cancel()
    Feedback.tap()
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
      pendingDelete = nil
      pendingDiscard = nil
      loadUnsaved()
    }
  }

  /// Removes the brew (or Unsaved Brew) that was waiting out its Undo window. A write
  /// failure puts it back and says so, so nothing disappears without being deleted.
  private func commitPendingDelete() {
    deleteTimer?.cancel()
    if let entry = pendingDiscard {
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDiscard = nil }
      if case .failure(.removeFailed(let message)) = entry.store.clear() {
        deleteError = "The unsaved brew was not discarded. \(message)"
      }
      loadUnsaved()
    }
    guard let id = pendingDelete else { return }
    let store = Store(context: context)
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDelete = nil }
    guard let brew = try? store.find(Brew.self, id: id) else { return }
    context.delete(brew)
    if case .failure(.saveFailed(let message)) = store.save() {
      context.rollback()
      deleteError = "The brew was not deleted. \(message)"
    } else {
      TasteReminder.cancel(brewID: id)
    }
  }
}

enum JournalStorage {
  static let methodKey = "journal.filter.method"
  static let beanKey = "journal.filter.bean"
  static let grinderKey = "journal.filter.grinder"
  static let favoritesKey = "journal.filter.favorites"
  static let sortKey = "journal.sort"
  static let layoutKey = "journal.layout"

  /// Forgets the remembered filter, order and layout (UI tests start from a known list).
  static func reset(_ defaults: UserDefaults = .standard) {
    for key in [methodKey, beanKey, grinderKey, favoritesKey, sortKey, layoutKey] {
      defaults.removeObject(forKey: key)
    }
  }
}

// MARK: Pieces

/// A brew left without saving: what it is, whether it is new or an edit, and
/// when it was last changed.
private struct UnsavedBrewRow: View {
  let entry: SavedDraft
  let methods: [BrewMethod]
  @AppStorage(BrewYield.unitKey) private var yieldUnit = BrewYield.defaultUnit.rawValue

  private var method: String? { methods.first { $0.id == entry.draft.methodID }?.name }
  private var title: String { entry.draft.beans?.first?.name ?? method ?? "Brew" }

  private var status: String {
    switch entry.kind {
    case .newBrew: "New brew, not saved"
    case .editing: "Changes not saved"
    case .repeating: "Brew again, not saved"
    }
  }

  var body: some View {
    HStack(alignment: .center, spacing: DS.Space.md) {
      VStack(alignment: .leading, spacing: 2) {
        Text(status.uppercased()).font(DS.Font.label).foregroundStyle(DS.signal)
        Text(title).font(.system(.title3, design: .serif, weight: .medium))
          .foregroundStyle(DS.ink).lineLimit(2)
        Text(subtitle).font(.subheadline).foregroundStyle(DS.ink2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
        .foregroundStyle(DS.ink2).accessibilityHidden(true)
    }
    .padding(DS.Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityHint("Opens it so you can finish and save it")
    .accessibilityIdentifier("journal.unsaved.row")
  }

  /// "Last changed Oct 28, 3:29 PM · Cone dripper · 12 oz"
  private var subtitle: String {
    var text =
      "Last changed "
      + entry.changedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    if let method, method != title { text += " · \(method)" }
    if let amount = (BrewYield(rawValue: yieldUnit) ?? .ml).amountText(
      doseG: entry.draft.doseG, waterG: entry.draft.waterG, yieldG: entry.draft.yieldG)
    {
      text += " · \(amount)"
    }
    return text
  }
}

/// One brew in the list: method and grade, when, the numbers, and a note preview.
/// One past brew, in the Today card's manner: the bean large, when and on what, the
/// rating on the right, then the numbers, the tastes and the notes with room to breathe.
private struct BrewRow: View {
  let brew: Brew
  let units: UnitPreferences

  private var title: String { brew.beanNames.first ?? brew.method?.name ?? "Brew" }

  var body: some View {
    VStack(alignment: .leading, spacing: DS.Space.md) {
      HStack(alignment: .firstTextBaseline, spacing: DS.Space.md) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.system(.title3, design: .serif, weight: .medium))
            .foregroundStyle(DS.ink).lineLimit(2)
          Text(subtitle).font(.subheadline).foregroundStyle(DS.ink2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let grade = brew.ratingTenths, grade > 0 {
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(Rating.text(grade)).font(.system(.title2, design: .serif, weight: .semibold))
              .foregroundStyle(DS.ink)
            Text("/10").font(.footnote).foregroundStyle(DS.ink2)
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Rated \(Rating.text(grade)) of 10")
        }
        if brew.isFavorite { FavoriteStar() }
      }
      if let recipe = BrewRecipeInfo(brew) { BrewRecipeChip(info: recipe) }
      if !stats.isEmpty {
        HStack(alignment: .top, spacing: DS.Space.lg) {
          ForEach(stats, id: \.name) { stat in
            VStack(alignment: .leading, spacing: 2) {
              Text(stat.value).font(DS.Font.mono(.subheadline)).foregroundStyle(DS.ink)
              Text(stat.name).font(.caption).foregroundStyle(DS.ink2)
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      if !tags.isEmpty {
        HStack(spacing: DS.Space.xs) {
          ForEach(tags, id: \.self) { tag in
            Text(tag).font(.caption.weight(.semibold)).foregroundStyle(DS.ink)
              .padding(.horizontal, DS.Space.sm).padding(.vertical, 4)
              .background(DS.ink.opacity(0.06), in: Capsule())
          }
        }
      }
      if !brew.notes.isEmpty {
        Text(brew.notes).font(.footnote).foregroundStyle(DS.ink).lineLimit(2)
      }
      if let dialIn {
        Text(dialIn).font(.footnote.weight(.medium)).foregroundStyle(DS.signal)
          .accessibilityIdentifier("journal.row.dialin")
      }
    }
    .padding(DS.Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  /// "Oct 27, 8:12 AM · Cone dripper", and the other beans of a blend.
  private var subtitle: String {
    var text = brew.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    if let method = brew.method?.name, method != title { text += " · \(method)" }
    let others = brew.beanNames.dropFirst()
    if !others.isEmpty { text += " · with " + others.joined(separator: ", ") }
    return text
  }

  private var stats: [(name: String, value: String)] {
    var stats: [(name: String, value: String)] = []
    if let dose = brew.doseG, let water = brew.waterG {
      stats.append(
        (
          "dose : water",
          "\(RecipeFormat.weight(dose, units)) : \(RecipeFormat.weight(water, units))"
        ))
    }
    if let ratio = BrewMath.ratioLabel(BrewMath.ratio(doseG: brew.doseG, waterG: brew.waterG)) {
      stats.append(("ratio", ratio))
    }
    if let seconds = brew.totalTimeS { stats.append(("time", RecipeFormat.clock(seconds))) }
    return stats
  }

  /// The tastes picked and the grind, as small tags.
  private var tags: [String] {
    var tags = brew.verdicts.map(\.rawValue.capitalized)
    if let output = brew.yieldG { tags.append("Yield \(RecipeFormat.weight(output, units))") }
    if let grind = brew.grindSetting { tags.append("Grind \(grind)") }
    return tags
  }

  /// The suggestion this cup produced and the one it followed (X4).
  private var dialIn: String? {
    var parts: [String] = []
    if let made = (brew.suggestionsMade ?? []).max(by: { $0.createdAt < $1.createdAt }) {
      parts.append("Next: \(SuggestionFormat.headline(made, units))")
    }
    if let followed = brew.suggestionFollowed {
      parts.append("Followed: \(SuggestionFormat.headline(followed, units))")
    }
    return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
  }
}
