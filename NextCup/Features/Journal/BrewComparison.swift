import NextCupKit
import SwiftData
import SwiftUI

/// A comparison always follows Brew Again's source, even if another bag was brewed in between.
struct BrewComparison {
  struct Row: Identifiable {
    let id: String
    let before: String
    let after: String
  }

  let headline: String
  let reference: Date
  let outcomes: [Row]
  let changes: [Row]

  @MainActor
  init?(brew: Brew, store: Store, units: UnitPreferences = UnitStorage.preferences()) {
    guard brew.verdict != nil || (brew.ratingTenths ?? 0) > 0,
      let id = brew.repeatSourceID, id != brew.id,
      let source = try? store.find(Brew.self, id: id)
    else { return nil }
    reference = source.date
    if let old = source.ratingTenths, let new = brew.ratingTenths, old > 0, new > 0 {
      let delta = new - old
      headline =
        delta == 0
        ? "Same rating" : "Rated \(Rating.text(abs(delta))) \(delta > 0 ? "higher" : "lower")"
    } else {
      headline = "How it changed"
    }

    func row(_ title: String, _ before: String?, _ after: String?) -> Row? {
      let lhs = before ?? ""
      let rhs = after ?? ""
      guard !lhs.isEmpty || !rhs.isEmpty else { return nil }
      return Row(id: title, before: lhs.isEmpty ? "—" : lhs, after: rhs.isEmpty ? "—" : rhs)
    }
    func taste(_ cup: Brew) -> String {
      cup.verdicts.map { $0.rawValue.capitalized }.joined(separator: ", ")
    }
    func weight(_ grams: Double?) -> String? { grams.map { RecipeFormat.weight($0, units) } }
    func temp(_ amount: Double?) -> String? { amount.map { RecipeFormat.temperature($0, units) } }
    func rating(_ cup: Brew) -> String? {
      guard let value = cup.ratingTenths, value > 0 else { return nil }
      return Rating.text(value)
    }

    outcomes = [
      row("Rating", rating(source), rating(brew)),
      row("Taste", taste(source), taste(brew)),
    ].compactMap { $0 }
    let settings: [Row?] = [
      row(
        "Beans", source.beanNames.sorted().joined(separator: ", "),
        brew.beanNames.sorted().joined(separator: ", ")),
      row("Method", source.method?.name, brew.method?.name),
      row("Grinder", source.grinder?.name, brew.grinder?.name),
      row("Grind", source.grindSetting, brew.grindSetting),
      row("Dose", weight(source.doseG), weight(brew.doseG)),
      row(
        "Water", source.method?.recordsOutput == true ? nil : weight(source.waterG),
        brew.method?.recordsOutput == true ? nil : weight(brew.waterG)),
      row(
        "Yield", weight(source.method?.recordsOutput == true ? source.waterG : source.yieldG),
        weight(brew.method?.recordsOutput == true ? brew.waterG : brew.yieldG)),
      row("Temperature", temp(source.tempC), temp(brew.tempC)),
      row(
        "Time", source.totalTimeS.map(RecipeFormat.clock), brew.totalTimeS.map(RecipeFormat.clock)),
    ]
    changes = settings.compactMap { $0 }.filter { $0.before != $0.after }
  }
}

struct BrewComparisonCard: View {
  let comparison: BrewComparison
  var dismiss: (() -> Void)?
  var repeatBrew: (() -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: DS.Space.md) {
      HStack {
        Text(comparison.headline).font(DS.Font.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        if let dismiss {
          Button(action: dismiss) {
            Image(systemName: "xmark").frame(width: 44, height: 44)
          }.accessibilityLabel("Dismiss comparison")
        }
      }
      Text("Compared with \(comparison.reference.formatted(date: .abbreviated, time: .shortened))")
        .font(.footnote).foregroundStyle(DS.ink2)
      ForEach(comparison.outcomes) { row in comparisonRow(row) }
      Divider()
      if comparison.changes.isEmpty {
        Text("No changes to the recorded settings.").font(.subheadline).foregroundStyle(DS.ink2)
      } else {
        ForEach(comparison.changes) { row in comparisonRow(row) }
      }
      if let repeatBrew {
        SteelButton(title: "Brew this again", action: repeatBrew)
      }
    }
    .foregroundStyle(DS.ink)
    .padding(DS.Space.lg)
    .panel(DS.paper)
    .buttonStyle(.plain)
    .accessibilityIdentifier("brew.comparison")
  }

  private func comparisonRow(_ row: BrewComparison.Row) -> some View {
    LabeledContent {
      Text("\(row.before) → \(row.after)").monospacedDigit().multilineTextAlignment(.trailing)
        .foregroundStyle(DS.ink)
    } label: {
      Text(row.id).font(.subheadline).foregroundStyle(DS.ink2)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(row.id), previously \(row.before), now \(row.after)")
  }
}

struct RecentComparison: View {
  let id: UUID
  @Environment(AppRouter.self) private var router
  @Environment(\.modelContext) private var context

  var body: some View {
    let store = Store(context: context)
    if let brew = try? store.find(Brew.self, id: id),
      let comparison = BrewComparison(brew: brew, store: store)
    {
      BrewComparisonCard(
        comparison: comparison, dismiss: { router.comparisonID = nil },
        repeatBrew: {
          router.comparisonID = nil
          if !router.brewAgain(brew, store: store) { router.open(.brewAgain(id)) }
        })
    }
  }
}
