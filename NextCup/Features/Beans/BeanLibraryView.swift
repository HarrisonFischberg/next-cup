import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S03: the bean library. Bags grouped by whether they are ready to brew, each drawn as full
/// as it is, with where it stands between resting and past its peak. Searchable, filtered by
/// status (All, In use, Buy again, Wishlist, Finished) and sortable, with the status and order
/// remembered. Delete
/// is a swipe, the row's menu or a VoiceOver action, followed by an Undo toast;
/// the bean is only removed once the toast times out or the screen is left.
struct BeanLibraryView: View {
  @Environment(\.modelContext) private var context
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Query(sort: \Bean.createdAt, order: .reverse) private var beans: [Bean]
  @State private var search = ""
  /// Handed to the rows, so freshness moves on overnight.
  @State private var today = Date.now
  @State private var editor: BeanEditorTarget?
  /// The editor opened straight into a capture (the AI flow), its own sheet so the start is
  /// never read stale.
  @State private var captureStart: BeanCaptureStart?
  /// A bean just saved from a scan; its taste question opens once the editor has gone.
  @State private var scannedBean: Bean?
  @State private var adviceBean: Bean?
  @State private var pendingDelete: UUID?
  @State private var deleteTimer: Task<Void, Never>?
  @State private var error: String?
  @AppStorage(BeanStorage.statusKey) private var statusChoice = BeanStatusFilter.all.rawValue
  @AppStorage(BeanStorage.sortKey) private var sortChoice = BeanSort.recent.rawValue
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue

  private static let undoSeconds = 6

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  private var service: BeanService { BeanService(store: Store(context: context)) }

  /// Every bean except the one waiting out its Undo window.
  private var library: [Bean] { beans.filter { $0.id != pendingDelete } }

  private var filter: BeanFilter {
    BeanFilter(
      search: search, status: BeanStatusFilter(rawValue: statusChoice) ?? .all,
      sort: BeanSort(rawValue: sortChoice) ?? .recent)
  }

  var body: some View {
    let shown = filter.apply(to: library)
    Group {
      if library.isEmpty {
        ScrollView {
          EmptyState(
            title: "No beans yet",
            message: "Add a bag to track its freshness and how much is left.")
          VStack(spacing: DS.Space.md) {
            aiCallout
            SteelButton(title: "Enter it yourself", kind: .secondary, action: addBean)
          }
          .padding(.horizontal, DS.Space.xl)
        }
      } else if shown.isEmpty {
        ScrollView {
          EmptyState(
            title: "No matches", message: "No bean matches. Try fewer words or clear the filters.",
            actionTitle: "Clear filters", action: clearFilters)
        }
      } else {
        list(shown)
      }
    }
    .background(DS.bg)
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        CollectionHeader(
          title: "Beans", id: "beans", searchPrompt: "Search beans", search: $search,
          canSearch: !library.isEmpty
        ) { addButton }
        // While a status narrows the page its name stays in view; otherwise the button sits
        // beside the first heading.
        if !library.isEmpty, filter.status != .all {
          filterMenu.frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, DS.Space.lg)
        }
      }
      .background(DS.bg)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { toast }
    .sheet(item: $editor, onDismiss: showAdvice) { target in
      BeanEditorView(target: target, afterScan: { scannedBean = $0 }) { editor = nil }
    }
    .sheet(item: $captureStart, onDismiss: showAdvice) { start in
      BeanEditorView(target: .new, start: start, afterScan: { scannedBean = $0 }) {
        captureStart = nil
      }
    }
    .sheet(item: $adviceBean) { bean in
      BeanBrewAdviceView(bean: bean) { adviceBean = nil }
    }
    // The page draws its own title, search and buttons, so the bar would only be an empty strip.
    .navigationTitle("Beans")
    .toolbar(.hidden, for: .navigationBar)
    .scrollDismissesKeyboard(.immediately)
    // A marker, not an identifier on the list: that would replace the
    // identifiers of the rows inside it.
    .background {
      Color.clear.accessibilityElement().accessibilityIdentifier("tab.root.beans")
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { commitPendingDelete() } else { today = .now }
    }
    .onDayChange { today = .now }
    .onDisappear { commitPendingDelete() }
  }

  // MARK: List

  private func list(_ shown: [Bean]) -> some View {
    let sections = BeanSection.sections(shown, sort: filter.sort, today: today)
    return List {
      if let error {
        StateBanner(kind: .error, message: error, actionTitle: "Dismiss") { self.error = nil }
          .accessibilityIdentifier("beans.error")
          .listRowInsets(EdgeInsets())
          .listRowBackground(DS.bg)
      }
      ForEach(sections) { section in
        HStack {
          CollectionHeading(section.title)
          Spacer(minLength: DS.Space.sm)
          if filter.status == .all, section.id == sections.first?.id { filterMenu }
        }
        .frame(minHeight: DS.Size.minTap)
        .listRowInsets(
          EdgeInsets(
            top: DS.Space.xs, leading: DS.Space.lg, bottom: 0, trailing: DS.Space.lg)
        )
        .listRowBackground(DS.bg).listRowSeparator(.hidden)
        ForEach(section.beans) { row($0) }
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .environment(\.defaultMinListRowHeight, DS.Size.minTap)
    .accessibilityIdentifier("beans.list")
  }

  private func row(_ bean: Bean) -> some View {
    NavigationLink(value: DeepLink.bean(bean.id)) {
      BeanRow(bean: bean, units: units, today: today)
    }
    .navigationLinkIndicatorVisibility(.hidden)
    .listRowInsets(
      EdgeInsets(
        top: DS.Space.sm, leading: DS.Space.lg, bottom: DS.Space.sm, trailing: DS.Space.lg)
    )
    .listRowBackground(DS.bg).listRowSeparator(.hidden)
    .swipeActions(edge: .leading, allowsFullSwipe: true) {
      let finished = bean.status == .finished
      Button {
        set(bean, finished ? .inUse : .finished)
      } label: {
        Label(
          finished ? "Back in use" : "Finished",
          systemImage: finished ? "arrow.uturn.backward" : "checkmark")
      }
      .tint(DS.steel)
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      Button(role: .destructive) {
        delete(bean)
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
    .contextMenu {
      Button {
        editor = .edit(bean.id)
      } label: {
        Label("Edit", systemImage: "pencil")
      }
      Menu {
        ForEach(BeanStatus.allCases, id: \.self) { status in
          Button(status.title) { set(bean, status) }
        }
      } label: {
        Label("Move to", systemImage: "tray")
      }
      Button(role: .destructive) {
        delete(bean)
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
    .accessibilityAction(named: "Edit") { editor = .edit(bean.id) }
    .accessibilityAction(named: bean.status == .finished ? "Back in use" : "Mark finished") {
      set(bean, bean.status == .finished ? .inUse : .finished)
    }
    .accessibilityAction(named: "Delete") { delete(bean) }
    .accessibilityIdentifier("beans.row.\(bean.name)")
  }

  // MARK: Filter

  private var filterMenu: some View {
    let active = filter
    return Menu {
      Picker("Status", selection: $statusChoice) {
        ForEach(BeanStatusFilter.allCases) { Text($0.title).tag($0.rawValue) }
      }
      Picker("Order", selection: $sortChoice) {
        ForEach(BeanSort.allCases) { Text($0.title).tag($0.rawValue) }
      }
    } label: {
      CollectionFilterLabel(text: active.status == .all ? nil : active.status.title)
    }
    .accessibilityLabel("Filter")
    .accessibilityValue("\(active.status.title), \(active.sort.title)")
    .accessibilityIdentifier("beans.filter")
  }

  private var addButton: some View {
    Menu {
      Button("Scan a bag with AI", systemImage: "sparkles") { captureStart = .aiFlow }
        .accessibilityIdentifier("beans.add.scan")
      Button("Enter it yourself", systemImage: "square.and.pencil", action: addBean)
        .accessibilityIdentifier("beans.add.manual")
    } label: {
      CollectionAddLabel()
    }
    .accessibilityLabel("Add a bean")
    .accessibilityIdentifier("beans.add")
  }

  /// The quickest way in: straight into the AI flow (barcode, QR, both sides of the bag).
  private var aiCallout: some View {
    SteelButton(title: "Scan a bag with AI") {
      captureStart = .aiFlow
    }
    .accessibilityHint(
      "Scan the barcode, QR code and both sides of the bag, and AI fills in the bean"
    )
    .accessibilityIdentifier("beans.aiAdd")
  }

  private func addBean() {
    editor = .new
  }

  private func showAdvice() {
    adviceBean = scannedBean
    scannedBean = nil
  }

  private func clearFilters() {
    search = ""
    statusChoice = BeanStatusFilter.all.rawValue
  }

  private func set(_ bean: Bean, _ status: BeanStatus) {
    switch service.setStatus(bean, status) {
    case .success:
      error = nil
      Feedback.tap()
    case .failure(let failure):
      error = failure.message
    }
  }

  // MARK: Delete with Undo

  @ViewBuilder private var toast: some View {
    if pendingDelete != nil {
      SteelToast(message: "Bean deleted", actionTitle: "Undo", action: undoDelete)
        .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.sm)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .accessibilityIdentifier("beans.toast")
    }
  }

  private func delete(_ bean: Bean) {
    commitPendingDelete()
    Feedback.lift()
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDelete = bean.id }
    deleteTimer = Task {
      try? await Task.sleep(for: .seconds(Self.undoSeconds))
      guard !Task.isCancelled else { return }
      commitPendingDelete()
    }
  }

  private func undoDelete() {
    deleteTimer?.cancel()
    Feedback.tap()
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDelete = nil }
  }

  /// Removes the bean that was waiting out its Undo window. A write failure puts
  /// the bean back and says so, so nothing disappears without being deleted.
  private func commitPendingDelete() {
    deleteTimer?.cancel()
    guard let id = pendingDelete else { return }
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { pendingDelete = nil }
    guard let bean = try? Store(context: context).find(Bean.self, id: id) else { return }
    if case .failure(let failure) = service.delete(bean) {
      error = "The bean was not deleted. \(failure.message)"
    }
  }
}

enum BeanStorage {
  static let statusKey = "beans.filter.status"
  static let sortKey = "beans.sort"

  /// Forgets the remembered status and order (UI tests start from a known list).
  static func reset(_ defaults: UserDefaults = .standard) {
    for key in [statusKey, sortKey] { defaults.removeObject(forKey: key) }
  }
}

// MARK: Pieces

/// One bag in the list: the bag as full as it is, its name and rating, where it stands between
/// resting and past its peak, and what is left.
private struct BeanRow: View {
  let bean: Bean
  let units: UnitPreferences
  /// From the page, so a new day redraws the row.
  let today: Date
  @Environment(\.dynamicTypeSize) private var dts

  /// A bag that is finished or still wished for has no freshness to follow.
  private var isOnHand: Bool { bean.status == .inUse || bean.status == .buyAgain }
  private var isLow: Bool { bean.stockLevel == .low || bean.stockLevel == .empty }

  var body: some View {
    // At the accessibility text sizes the words need the whole width, so the bag goes on top.
    let layout =
      dts.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
      : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.lg))
    layout {
      BeanBag(
        fraction: bean.status == .wishlist
          ? nil : bean.status == .finished ? bean.fillFraction ?? 0 : bean.fillFraction)
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
          Text(bean.name.dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
          if bean.isDecaf { Tag(text: "Decaf") }
          if bean.status == .buyAgain { Tag(text: bean.status.title) }
          Spacer(minLength: 0)
          if let tenths = bean.ratingTenths, tenths > 0 {
            Text(Rating.text(tenths)).font(DS.Font.mono(.headline, .heavy))
              .foregroundStyle(DS.ink)
              .accessibilityLabel("Rated \(Rating.text(tenths)) of 10")
          }
        }
        if !bean.subtitle.isEmpty {
          Text(bean.subtitle).font(.footnote).foregroundStyle(DS.ink2)
        }
        if isOnHand, let age = bean.ageDays(today: today) {
          FreshnessTrack(age: age).padding(.vertical, 2)
        }
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
            when
            Spacer(minLength: DS.Space.sm)
            stock
          }
          VStack(alignment: .leading, spacing: 2) {
            when
            stock
          }
          .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote.weight(.semibold))
        if let grind = BeanText.grindLine(bean) {
          Text(grind).font(.footnote).foregroundStyle(DS.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var when: some View {
    Text(isOnHand ? BeanText.freshnessLine(bean, today: today) : bean.status.title).foregroundStyle(
      DS.ink)
  }

  @ViewBuilder private var stock: some View {
    if bean.status != .wishlist {
      Text(BeanText.stockLine(bean, units: units)).foregroundStyle(isLow ? DS.error : DS.ink)
    }
  }
}

/// A coffee bag filled to what is left in it. A nil `fraction` is a bag whose amount is not
/// known: a dotted outline. Decorative: the amount is written beside it.
struct BeanBag: View {
  let fraction: Double?

  var body: some View {
    Canvas { ctx, size in
      ctx.scaleBy(x: size.width / 72, y: size.height / 98)
      if let fraction, fraction > 0 {
        // A little always shows while there is any, and a full bag stops at the fold.
        let level = 92 - 66 * max(fraction, 0.05)
        let inside = Path(
          roundedRect: CGRect(x: 9, y: 26, width: 54, height: 66),
          cornerRadii: RectangleCornerRadii(bottomLeading: 4, bottomTrailing: 4))
        ctx.drawLayer { layer in
          layer.clip(to: inside)
          layer.fill(
            Path(CGRect(x: 9, y: level, width: 54, height: 92 - level)), with: .color(DS.beans))
        }
      }
      var bag = Path()
      bag.move(to: CGPoint(x: 6, y: 22))
      bag.addLine(to: CGPoint(x: 13, y: 5))
      bag.addLine(to: CGPoint(x: 59, y: 5))
      bag.addLine(to: CGPoint(x: 66, y: 22))
      bag.addLine(to: CGPoint(x: 66, y: 89))
      bag.addQuadCurve(to: CGPoint(x: 60, y: 95), control: CGPoint(x: 66, y: 95))
      bag.addLine(to: CGPoint(x: 12, y: 95))
      bag.addQuadCurve(to: CGPoint(x: 6, y: 89), control: CGPoint(x: 6, y: 95))
      bag.closeSubpath()
      bag.move(to: CGPoint(x: 6, y: 22))
      bag.addLine(to: CGPoint(x: 66, y: 22))
      ctx.stroke(
        bag, with: .color(DS.ink),
        style: StrokeStyle(
          lineWidth: 3.2, lineCap: .round, lineJoin: .round, dash: fraction == nil ? [0.1, 7] : []))
      guard fraction != nil else { return }
      var flap = Path()
      flap.addLines([
        CGPoint(x: 13, y: 5), CGPoint(x: 59, y: 5), CGPoint(x: 62.5, y: 13.5),
        CGPoint(x: 9.5, y: 13.5),
      ])
      flap.closeSubpath()
      ctx.fill(flap, with: .color(DS.signal))
      ctx.stroke(flap, with: .color(DS.ink), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }
    .frame(width: 66, height: 90)
    .accessibilityHidden(true)
  }
}

/// Days since roast on one line: resting, the peak in the accent, then past it, with a marker
/// at today. Decorative: the date that matters is written under it.
struct FreshnessTrack: View {
  let age: Int
  private static let windows = FreshnessWindows()
  /// The line runs a few days past the peak; anything older sits at its end.
  private static let days = Double(windows.peakEndDay + 5)

  var body: some View {
    Canvas { ctx, size in
      let mid = size.height / 2
      let radius: CGFloat = 6
      let run = size.width - radius * 2 - 2
      func x(_ day: Double) -> CGFloat { radius + 1 + run * min(max(day / Self.days, 0), 1) }
      func line(_ from: CGFloat, _ to: CGFloat) -> Path {
        Path { path in
          path.move(to: CGPoint(x: from, y: mid))
          path.addLine(to: CGPoint(x: to, y: mid))
        }
      }
      ctx.stroke(
        line(x(0), x(Self.days)), with: .color(DS.line.opacity(0.4)),
        style: StrokeStyle(lineWidth: 4, lineCap: .round))
      ctx.stroke(
        line(x(Double(Self.windows.restingDays)), x(Double(Self.windows.peakEndDay))),
        with: .color(DS.accent), lineWidth: 5)
      let marker = Path(
        ellipseIn: CGRect(
          x: x(Double(age)) - radius, y: mid - radius, width: radius * 2, height: radius * 2))
      ctx.fill(marker, with: .color(DS.bg))
      ctx.stroke(marker, with: .color(DS.ink), lineWidth: 2.5)
    }
    .frame(height: 16)
    .accessibilityHidden(true)
  }
}

/// A small outlined word: a status or a flag. Text, never color alone.
struct Tag: View {
  let text: String

  var body: some View {
    Text(text.uppercased()).font(DS.Font.label).foregroundStyle(DS.ink2)
      .padding(.horizontal, DS.Space.sm).padding(.vertical, 2)
      .overlay(Rectangle().strokeBorder(DS.line, lineWidth: DS.rule))
      .fixedSize()
  }
}

/// Words for freshness and stock, shared by the list and the detail.
enum BeanText {
  /// The date that matters next: "Ready on Dec 23", "Peak until Dec 31", "Peak ended Dec 3".
  static func freshnessLine(
    _ bean: Bean, today: Date = Date(), calendar: Calendar = .current
  ) -> String {
    let state = bean.freshness(today: today, calendar: calendar)
    guard let age = bean.ageDays(today: today, calendar: calendar) else { return state.title }
    let windows = FreshnessWindows()
    /// The day the bag reaches `day`: that many days after the roast, plus the days it had
    /// spent in the freezer by then.
    func date(_ day: Int) -> String {
      var date = bean.roastDate ?? today
      for _ in 0..<10 {
        let short = day - (bean.ageDays(today: date, calendar: calendar) ?? day)
        guard short > 0 else { break }
        date = calendar.date(byAdding: .day, value: short, to: date) ?? date
      }
      let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        .month(.abbreviated).day()
      return date.formatted(
        calendar.isDate(date, equalTo: today, toGranularity: .year) || date > today
          ? style : style.year())
    }
    switch state {
    case .unknown: return state.title
    case .frozen: return "Frozen on day \(age)"
    case .resting: return "Ready on \(date(windows.restingDays))"
    case .peak: return "Peak until \(date(windows.peakEndDay))"
    case .pastPeak: return "Peak ended \(date(windows.peakEndDay))"
    }
  }

  /// Prefer the most recent favorite, balanced cup or 8+ rating. Show the
  /// actual signal so an unrated fallback is never presented as a success.
  static func grindLine(_ bean: Bean) -> String? {
    var latest: Brew?
    var successful: Brew?
    for use in bean.brewUses ?? [] {
      guard let brew = use.brew, !brew.isDraft,
        let setting = brew.grindSetting,
        !setting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { continue }
      if brew.date > (latest?.date ?? .distantPast) { latest = brew }
      if brew.isFavorite || brew.verdicts.contains(.balanced) || (brew.ratingTenths ?? 0) >= 80,
        brew.date > (successful?.date ?? .distantPast)
      {
        successful = brew
      }
    }
    guard let brew = successful ?? latest, let setting = brew.grindSetting else { return nil }
    let signal: String?
    if brew.isFavorite {
      signal = "Favorite"
    } else if brew.verdicts.contains(.balanced) {
      signal = "Balanced"
    } else if let rating = brew.ratingTenths, rating >= 80 {
      signal = "\(Rating.text(rating))/10"
    } else {
      signal = nil
    }
    let label = signal == nil ? "Last grind" : "Grind"
    return ["\(label) \(setting)", brew.grinder?.name, brew.method?.name, signal]
      .compactMap { $0 }.joined(separator: " · ")
  }

  /// Use the median amount taken from this bag per brew, including just
  /// this bean's share of a blend. Never assume a dose for a new bag.
  static func cupsLeft(_ bean: Bean) -> (label: String, doseG: Double)? {
    guard bean.status != .finished, let left = bean.remainingG, left > 0 else { return nil }
    var doses: [UUID: Double] = [:]
    for use in bean.brewUses ?? [] {
      guard let brew = use.brew, !brew.isDraft, use.grams > 0, use.grams.isFinite else { continue }
      doses[brew.id, default: 0] += use.grams
    }
    let amounts = doses.values.sorted()
    guard !amounts.isEmpty else { return nil }
    let middle = amounts.count / 2
    let dose = (amounts[middle] + amounts[(amounts.count - 1) / 2]) / 2
    guard let count = Int(exactly: (left / dose).rounded(.down)) else { return nil }
    let label = count == 0 ? "Under 1 cup" : "About \(count) \(count == 1 ? "cup" : "cups")"
    return (label, dose)
  }

  static func stockLine(_ bean: Bean, units: UnitPreferences) -> String {
    guard let left = bean.remainingG else { return "Amount not tracked" }
    let estimate = cupsLeft(bean).map { " · " + $0.label } ?? ""
    switch bean.stockLevel {
    case .empty: return "Empty"
    case .low: return "Low: \(RecipeFormat.weight(left, units)) left" + estimate
    default: return "\(RecipeFormat.weight(left, units)) left" + estimate
    }
  }
}
