import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S03: the bean library. Searchable, filtered by status (All, In use, Buy again,
/// Wishlist, Finished) and sortable, with the status and order remembered. Delete
/// is a swipe, the row's menu or a VoiceOver action, followed by an Undo toast;
/// the bean is only removed once the toast times out or the screen is left.
struct BeanLibraryView: View {
  @Environment(\.modelContext) private var context
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var dts
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Query(sort: \Bean.createdAt, order: .reverse) private var beans: [Bean]
  @State private var search = ""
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
          PageHeader("Beans").padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm)
          aiCallout.padding(.horizontal, DS.Space.lg)
          EmptyState(
            title: "No beans yet",
            message: "Add a bag to track its freshness and how much is left.",
            actionTitle: "Add a bean", action: addBean)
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
    .searchable(text: $search, prompt: "Search beans")
    .safeAreaInset(edge: .top, spacing: 0) { if !library.isEmpty { filterBar } }
    .safeAreaInset(edge: .bottom, spacing: 0) { toast }
    .toolbar {
      ToolbarItem(placement: .primaryAction) { SettingsGear(id: "beans.settings") }
      ToolbarItem(placement: .primaryAction) {
        Button(action: addBean) {
          Image(systemName: "plus")
        }
        .accessibilityLabel("Add a bean")
        .accessibilityIdentifier("beans.add")
      }
    }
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
    .navigationTitle("Beans")
    .toolbar(removing: .title)
    .navigationBarTitleDisplayMode(.inline)
    // A marker, not an identifier on the list: that would replace the
    // identifiers of the rows inside it.
    .background {
      Color.clear.accessibilityElement().accessibilityIdentifier("tab.root.beans")
    }
    .onChange(of: scenePhase) { _, phase in if phase != .active { commitPendingDelete() } }
    .onDisappear { commitPendingDelete() }
  }

  // MARK: List

  private func list(_ shown: [Bean]) -> some View {
    List {
      PageHeader("Beans")
        .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm)
        .listRowInsets(EdgeInsets()).listRowBackground(DS.bg).listRowSeparator(.hidden)
      aiCallout
        .listRowInsets(
          EdgeInsets(
            top: DS.Space.xs, leading: DS.Space.lg, bottom: DS.Space.sm, trailing: DS.Space.lg)
        )
        .listRowBackground(DS.bg).listRowSeparator(.hidden)
      if let error {
        StateBanner(kind: .error, message: error, actionTitle: "Dismiss") { self.error = nil }
          .accessibilityIdentifier("beans.error")
          .listRowInsets(EdgeInsets())
          .listRowBackground(DS.bg)
      }
      ForEach(shown) { bean in
        NavigationLink(value: DeepLink.bean(bean.id)) {
          BeanRow(bean: bean, units: units)
        }
        // Same soft card as the Journal's Past Brews; the wider trailing inset keeps the chevron inside.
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
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .environment(\.defaultMinListRowHeight, DS.Size.minTap)
    .accessibilityIdentifier("beans.list")
  }

  // MARK: Filter bar

  private var filterBar: some View {
    let layout =
      dts.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
      : AnyLayout(HStackLayout(spacing: DS.Space.sm))
    let active = filter
    return layout {
      FilterMenu(title: "Status", value: active.status.title) {
        Picker("Status", selection: $statusChoice) {
          ForEach(BeanStatusFilter.allCases) { Text($0.title).tag($0.rawValue) }
        }
      }
      .accessibilityIdentifier("beans.filter.status")
      FilterMenu(title: "Order", value: active.sort == .recent ? "Newest" : active.sort.title) {
        Picker("Order", selection: $sortChoice) {
          ForEach(BeanSort.allCases) { Text($0.title).tag($0.rawValue) }
        }
      }
      .accessibilityIdentifier("beans.filter.order")
    }
    .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(DS.bg)
    .overlay(alignment: .bottom) { Hairline() }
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

/// One bean in the list: name, roaster and origin, freshness, and what is left.
private struct BeanRow: View {
  let bean: Bean
  let units: UnitPreferences

  var body: some View {
    VStack(alignment: .leading, spacing: DS.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
        Text(bean.name.dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
        if bean.isDecaf { Tag(text: "Decaf") }
        Spacer(minLength: DS.Space.sm)
        if let grade = bean.ratingTenths, grade > 0 { GradeBadge(tenths: grade) }
      }
      if !bean.subtitle.isEmpty {
        Text(bean.subtitle).font(.footnote).foregroundStyle(DS.ink2)
      }
      Label(BeanText.freshnessLine(bean), systemImage: "clock")
        .font(.subheadline.weight(.medium)).foregroundStyle(DS.signal)
      if let grind = BeanText.grindLine(bean) {
        Text(grind).font(.subheadline.weight(.medium)).foregroundStyle(DS.ink)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: DS.Space.sm) {
        Text(BeanText.stockLine(bean, units: units)).font(DS.Font.mono(.footnote))
          .foregroundStyle(
            bean.stockLevel == .low || bean.stockLevel == .empty ? DS.error : DS.ink2)
        if bean.status != .inUse { Tag(text: bean.status.title) }
      }
    }
    .padding(DS.Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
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
  static func freshnessLine(_ bean: Bean, today: Date = Date()) -> String {
    let state = bean.freshness(today: today)
    guard let age = bean.ageDays(today: today), state != .unknown else { return state.title }
    return "\(state.title)  ·  day \(age)"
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
