import Foundation
import NextCupKit

enum JournalSort: String, CaseIterable, Identifiable {
  case newest, oldest, topGrade

  var id: String { rawValue }

  var title: String {
    switch self {
    case .newest: "Newest first"
    case .oldest: "Oldest first"
    case .topGrade: "Highest rating"
    }
  }
}

/// What the journal list shows: search text, optional equipment, bean, favorite status and an
/// order. Pure over `Brew` rows so the rules test without a view.
struct JournalFilter: Equatable {
  var search = ""
  var methodID: UUID?
  var beanName: String?
  var grinderID: UUID?
  var favoritesOnly = false
  var sort = JournalSort.newest

  private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Count menu filters separately from the visible search field.
  var activeCount: Int {
    [methodID != nil, beanName != nil, grinderID != nil, favoritesOnly].filter { $0 }.count
  }

  var isNarrowing: Bool { activeCount > 0 || !term.isEmpty }

  /// The latest untasted cup from today already has a dedicated action.
  /// Preserve newest-first order for all the other cups, regardless of journal filters.
  static func pendingTastings(in logged: [Brew], featuredID: UUID?) -> [Brew] {
    logged.filter { $0.id != featuredID && $0.verdict == nil }
  }

  func apply(to brews: [Brew], alreadyNewestFirst: Bool = false) -> [Brew] {
    let query = term
    let kept =
      methodID == nil && beanName == nil && query.isEmpty
      ? brews : brews.filter { matches($0, term: query) }
    // Filtering preserves the order supplied by the journal's SwiftData query.
    if sort == .newest && alreadyNewestFirst { return kept }
    switch sort {
    case .newest: return kept.sorted { $0.date > $1.date }
    case .oldest: return kept.sorted { $0.date < $1.date }
    case .topGrade:
      return kept.sorted {
        let (a, b) = ($0.ratingTenths ?? 0, $1.ratingTenths ?? 0)
        return a == b ? $0.date > $1.date : a > b
      }
    }
  }

  private func matches(_ brew: Brew, term: String) -> Bool {
    if favoritesOnly && !brew.isFavorite { return false }
    if let grinderID, brew.grinder?.id != grinderID { return false }
    if let methodID, brew.method?.id != methodID { return false }
    if let beanName, !brew.beanNames.contains(beanName) { return false }
    guard !term.isEmpty else { return true }
    if brew.notes.localizedStandardContains(term)
      || brew.method?.name.localizedStandardContains(term) == true
      || brew.recipe?.name.localizedStandardContains(term) == true
      || brew.grindSetting?.localizedStandardContains(term) == true
      || brew.verdicts.contains(where: { $0.rawValue.localizedStandardContains(term) })
      || brew.beanNames.contains(where: { $0.localizedStandardContains(term) })
    {
      return true
    }
    // Match the card after recipe deletion. Only decode a snapshot as a last resort.
    return brew.recipe == nil && brew.recipeSnapshot?.name.localizedStandardContains(term) == true
  }
}

extension Brew {
  /// Bean names as they were when the brew was logged.
  var beanNames: [String] {
    (beans ?? []).map(\.beanNameSnapshot).filter { !$0.isEmpty }
  }
}
