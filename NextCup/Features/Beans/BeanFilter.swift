import Foundation
import NextCupKit

enum BeanStatusFilter: String, CaseIterable, Identifiable {
  case all, inUse, buyAgain, wishlist, finished

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: "All"
    case .inUse: "In use"
    case .buyAgain: "Buy again"
    case .wishlist: "Wishlist"
    case .finished: "Finished"
    }
  }

  var status: BeanStatus? {
    switch self {
    case .all: nil
    case .inUse: .inUse
    case .buyAgain: .buyAgain
    case .wishlist: .wishlist
    case .finished: .finished
    }
  }
}

enum BeanSort: String, CaseIterable, Identifiable {
  case recent, name, roastDate, grade

  var id: String { rawValue }

  var title: String {
    switch self {
    case .recent: "Recently added"
    case .name: "Name"
    case .roastDate: "Roast date"
    case .grade: "Highest rating"
    }
  }
}

/// What the bean library shows: search text, a status and an order. Pure over
/// `Bean` rows so the rules test without a view.
struct BeanFilter: Equatable {
  var search = ""
  var status = BeanStatusFilter.all
  var sort = BeanSort.recent

  private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// True when something narrows the list, so "no results" can offer a way out.
  var isNarrowing: Bool { status != .all || !term.isEmpty }

  func apply(to beans: [Bean]) -> [Bean] {
    let kept = beans.filter(matches)
    switch sort {
    case .recent:
      return kept.sorted { $0.createdAt > $1.createdAt }
    case .name:
      return kept.sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
    case .roastDate:
      // Newest roast first; a bean with no roast date goes last.
      return kept.sorted {
        switch ($0.roastDate, $1.roastDate) {
        case (let a?, let b?): a > b
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
      }
    case .grade:
      return kept.sorted {
        let (a, b) = ($0.ratingTenths ?? 0, $1.ratingTenths ?? 0)
        return a == b ? $0.createdAt > $1.createdAt : a > b
      }
    }
  }

  private func matches(_ bean: Bean) -> Bool {
    if let wanted = status.status, bean.status != wanted { return false }
    guard !term.isEmpty else { return true }
    let fields: [String?] =
      [
        bean.name, bean.roaster?.name, bean.originCountry, bean.region, bean.farm, bean.process,
        bean.varietal,
      ] + bean.bagFlavorNotes
    return fields.contains { $0?.localizedStandardContains(term) == true }
  }
}

/// Beans under one heading, in the order the filter gave them.
struct BeanSection: Identifiable, Equatable {
  let title: String
  var beans: [Bean]
  var id: String { title }

  /// Bags in use by what their freshness means today, then the other statuses. A name or
  /// rating order is one list, since groups would break it up.
  static func sections(_ beans: [Bean], sort: BeanSort, today: Date = .now) -> [BeanSection] {
    guard !beans.isEmpty else { return [] }
    switch sort {
    case .name: return [BeanSection(title: "A to Z", beans: beans)]
    case .grade: return [BeanSection(title: sort.title, beans: beans)]
    case .recent, .roastDate: break
    }
    let order = [
      "Ready to brew", "Still resting", "Past peak", "Frozen", "No roast date",
      BeanStatus.buyAgain.title, BeanStatus.wishlist.title, BeanStatus.finished.title,
    ]
    let groups = Dictionary(grouping: beans) { bean in
      guard bean.status == .inUse else { return bean.status.title }
      return switch bean.freshness(today: today) {
      case .peak: "Ready to brew"
      case .resting: "Still resting"
      case .pastPeak: "Past peak"
      case .frozen: "Frozen"
      case .unknown: "No roast date"
      }
    }
    return order.compactMap { title in
      groups[title].map { BeanSection(title: title, beans: $0) }
    }
  }
}

// MARK: Display

extension RoastLevel {
  var title: String {
    switch self {
    case .ultraLight: "Ultra light"
    case .light: "Light"
    case .mediumLight: "Medium light"
    case .medium: "Medium"
    case .mediumDark: "Medium dark"
    case .dark: "Dark"
    }
  }
}

extension BeanStatus {
  var title: String {
    switch self {
    case .inUse: "In use"
    case .buyAgain: "Buy again"
    case .wishlist: "Wishlist"
    case .finished: "Finished"
    }
  }
}

extension FreshnessState {
  var title: String {
    switch self {
    case .unknown: "No roast date"
    case .resting: "Resting"
    case .peak: "Peak"
    case .pastPeak: "Past peak"
    case .frozen: "Frozen"
    }
  }
}

extension Bean {
  /// Grams each brew took from this bag.
  var usedG: [Double] { (brewUses ?? []).map(\.grams) }

  var remainingG: Double? {
    BeanStock.remainingG(
      bagWeightG: bagWeightG, usedG: usedG, adjustmentG: remainingAdjustmentG)
  }

  /// How full the bag is, 0...1; nil when the bag's weight is not known.
  var fillFraction: Double? {
    guard let remainingG, let bagWeightG, bagWeightG > 0 else { return nil }
    return min(max(remainingG / bagWeightG, 0), 1)
  }

  var stockLevel: StockLevel {
    BeanStock.level(remainingG: remainingG, bagWeightG: bagWeightG)
  }

  /// The time in the freezer, if any, so frozen days do not age the beans.
  var frozenSpans: [FrozenSpan] {
    guard let frozenOn else { return [] }
    return [FrozenSpan(frozenOn: frozenOn, thawedOn: thawedOn)]
  }

  func freshness(today: Date = Date(), calendar: Calendar = .current) -> FreshnessState {
    Freshness.state(
      roastDate: roastDate, frozenSpans: frozenSpans, today: today, calendar: calendar)
  }

  func ageDays(today: Date = Date(), calendar: Calendar = .current) -> Int? {
    Freshness.ageDays(
      roastDate: roastDate, frozenSpans: frozenSpans, today: today, calendar: calendar)
  }

  /// "Roaster · Ethiopia" for rows and headings.
  var subtitle: String {
    [roaster?.name, originCountry].compactMap { $0 }.filter { !$0.isEmpty }.joined(
      separator: "  ·  ")
  }
}
