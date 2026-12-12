import NextCupKit
import SwiftUI

/// One line of a before/after comparison of two sets of steps.
struct StepChange: Identifiable, Equatable {
  enum Status { case same, changed, added, removed }

  let id: Int
  var before: RecipeStepDraft?
  var after: RecipeStepDraft?

  var timeChanged: Bool {
    guard let before, let after else { return false }
    return before.startOffsetS != after.startOffsetS
  }

  var waterChanged: Bool {
    guard let before, let after else { return false }
    return before.targetCumulativeWaterG != after.targetCumulativeWaterG
  }

  var textChanged: Bool {
    guard let before, let after else { return false }
    return before.instruction != after.instruction
  }

  var status: Status {
    if before == nil { return .added }
    if after == nil { return .removed }
    return timeChanged || waterChanged || textChanged ? .changed : .same
  }

  /// The step to draw: the new one, or the old one for a step that was taken out.
  var shown: RecipeStepDraft { after ?? before ?? RecipeStepDraft() }

  var badge: String? {
    switch status {
    case .same: nil
    case .changed: "Changed"
    case .added: "New"
    case .removed: "Removed"
    }
  }

  /// What VoiceOver reads for the row.
  func spoken(_ units: UnitPreferences) -> String {
    let step = RecipeFormat.spokenStep(
      kind: shown.kind, startOffsetS: shown.startOffsetS, targetG: shown.targetCumulativeWaterG,
      units: units)
    var parts = [badge.map { "\($0): \(step)" } ?? step]
    if timeChanged, let before { parts.append("was at \(RecipeFormat.clock(before.startOffsetS))") }
    if waterChanged, let old = before?.targetCumulativeWaterG {
      parts.append("was \(RecipeFormat.weight(old, units))")
    }
    if textChanged, let after { parts.append("now reads: \(after.instruction)") }
    return parts.joined(separator: ", ")
  }
}

enum StepsDiff {
  /// Pairs the steps of two recipes in order. Steps of the same kind are matched (the
  /// longest run that keeps both orders), so a step put in or taken out shows as that and
  /// does not make every step after it look changed.
  static func changes(from before: [RecipeStepDraft], to after: [RecipeStepDraft])
    -> [StepChange]
  {
    let n = before.count
    let m = after.count
    var longest = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        longest[i][j] =
          before[i].kind == after[j].kind
          ? longest[i + 1][j + 1] + 1 : max(longest[i + 1][j], longest[i][j + 1])
      }
    }
    var rows: [StepChange] = []
    var i = 0
    var j = 0
    while i < n || j < m {
      if i < n, j < m, before[i].kind == after[j].kind {
        rows.append(StepChange(id: rows.count, before: before[i], after: after[j]))
        i += 1
        j += 1
      } else if j >= m || (i < n && longest[i + 1][j] >= longest[i][j + 1]) {
        rows.append(StepChange(id: rows.count, before: before[i], after: nil))
        i += 1
      } else {
        rows.append(StepChange(id: rows.count, before: nil, after: after[j]))
        j += 1
      }
    }
    return rows
  }

  /// What a recipe brews, without the ids its steps get each time it is read: two drafts
  /// of the same recipe have the same key.
  static func key(_ draft: RecipeDraft) -> String {
    let numbers = "\(draft.doseG)|\(draft.waterG)|\(draft.tempC ?? 0)|\(draft.totalTimeS ?? 0)"
    return draft.steps.reduce(into: numbers) { key, step in
      key +=
        "|\(step.kind.rawValue),\(step.startOffsetS),"
        + "\(step.targetCumulativeWaterG ?? 0),\(step.instruction)"
    }
  }

  /// The recipe's own numbers that differ, as "Total time 3:30 to 4:00".
  static func figures(from before: RecipeDraft, to after: RecipeDraft, units: UnitPreferences)
    -> [String]
  {
    var lines: [String] = []
    func add(_ label: String, _ old: String?, _ new: String?) {
      guard let old, let new, old != new else { return }
      lines.append("\(label) \(old) to \(new)")
    }
    add("Coffee", RecipeFormat.weight(before.doseG, units), RecipeFormat.weight(after.doseG, units))
    add(
      "Water", RecipeFormat.weight(before.waterG, units), RecipeFormat.weight(after.waterG, units))
    add(
      "Temperature", before.tempC.map { RecipeFormat.temperature($0, units) },
      after.tempC.map { RecipeFormat.temperature($0, units) })
    add(
      "Total time", before.totalTimeS.map { RecipeFormat.clock($0) },
      after.totalTimeS.map { RecipeFormat.clock($0) })
    return lines
  }
}

/// A comparison as two columns, Before and After, a step to a line. A changed step carries
/// a word and an outline, never colour alone.
struct StepChangeColumns: View {
  let changes: [StepChange]
  let units: UnitPreferences

  var body: some View {
    Grid(alignment: .topLeading, horizontalSpacing: DS.Space.sm, verticalSpacing: DS.Space.sm) {
      GridRow {
        Text("BEFORE").font(DS.Font.label).foregroundStyle(DS.ink2)
        Text("AFTER").font(DS.Font.label).foregroundStyle(DS.accent)
      }
      .accessibilityHidden(true)
      ForEach(changes) { change in
        GridRow {
          cell(change.before, lit: false, badge: nil, words: change.textChanged)
          cell(
            change.after, lit: change.status != .same, badge: change.badge,
            words: change.textChanged)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(change.spoken(units))
        .accessibilityIdentifier("recipe.revise.step.\(change.id)")
      }
    }
  }

  /// `words` adds the instruction, for a step whose wording is what changed.
  @ViewBuilder private func cell(
    _ step: RecipeStepDraft?, lit: Bool, badge: String?, words: Bool
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: DS.radius * 0.6, style: .continuous)
    VStack(alignment: .leading, spacing: 2) {
      if let step {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
          Text(RecipeFormat.clock(step.startOffsetS)).font(DS.Font.mono(.subheadline, .semibold))
            .foregroundStyle(lit ? DS.accent : DS.ink2)
          Spacer(minLength: 0)
          if let target = step.targetCumulativeWaterG {
            Text(RecipeFormat.weight(target, units)).font(DS.Font.mono(.caption, .bold))
              .foregroundStyle(lit ? DS.ink : DS.ink2)
          }
        }
        Text(RecipeFormat.title(step.kind)).font(.subheadline.weight(.semibold))
          .foregroundStyle(lit ? DS.ink : DS.ink2)
        if words, !step.instruction.isEmpty {
          Text(step.instruction).font(.footnote).foregroundStyle(DS.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
        if lit, let badge {
          Text(badge).font(.caption2.weight(.bold)).foregroundStyle(DS.accent)
        }
      } else {
        Text(badge == "Removed" ? "Taken out" : "No step").font(.subheadline)
          .foregroundStyle(DS.ink2)
      }
    }
    .padding(DS.Space.sm)
    .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
    .background(DS.paper, in: shape)
    .overlay(shape.strokeBorder(lit ? DS.accent : .clear, lineWidth: 1.5))
  }
}

/// What the AI changed and why, one line each.
struct ReviewChangesList: View {
  let changes: [RecipeReviewAI.Change]

  var body: some View {
    ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
      HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
        Image(systemName: "sparkles").foregroundStyle(DS.accent).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(change.what).font(.body.weight(.semibold)).foregroundStyle(DS.ink)
          if !change.why.isEmpty {
            Text(change.why).font(.subheadline).foregroundStyle(DS.ink2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .accessibilityElement(children: .combine)
    }
  }
}
