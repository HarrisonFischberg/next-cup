import NextCupKit
import SwiftUI

/// One step as the Start brew screen shows it, already scaled to the cup being made.
struct BrewStepRow: Identifiable {
  let index: Int
  /// As brewed: a brew changed to fit the brewer has steps the recipe does not.
  let step: RecipeStepDraft
  var startS: Int { step.startOffsetS }
  var target: Double? { step.targetCumulativeWaterG }
  var id: Int { index }
  var time: String { RecipeFormat.clock(startS) }
  var name: String { RecipeFormat.title(step.kind) }
}

/// Title, a one-line summary and a quiet Edit. With `ai`, a filled "Edit with AI" pill sits
/// beside an Edit that keeps only its icon, so both fit the line.
private struct StepsHeader: View {
  let rows: [BrewStepRow]
  let totalS: Int
  let units: UnitPreferences
  let onEdit: () -> Void
  var ai: BrewStepsCard.HeaderAI?
  @Environment(\.dynamicTypeSize) private var dts

  var body: some View {
    let layout =
      dts.isAccessibilitySize && ai != nil
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
      : AnyLayout(HStackLayout(alignment: .center))
    layout {
      VStack(alignment: .leading, spacing: 2) {
        Text("Brew steps".dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
          .accessibilityAddTraits(.isHeader)
        Text(summary).font(.footnote).foregroundStyle(DS.ink2)
      }
      if !(dts.isAccessibilitySize && ai != nil) { Spacer(minLength: DS.Space.sm) }
      HStack(spacing: DS.Space.sm) {
        if let ai {
          Button(action: ai.action) {
            HStack(spacing: 6) {
              AISpark()
              Text(ai.title).foregroundStyle(DS.onSignal).lineLimit(1)
            }
            .fixedSize()
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, DS.Space.md).frame(minHeight: 36)
            .background(DS.signal, in: Capsule())
            .contentShape(Capsule())
          }
          .buttonStyle(PressableStyle())
          .frame(minHeight: DS.Size.minTap)
          .accessibilityHint("Say what is off with these steps and the AI changes only that")
          .accessibilityIdentifier("recipe.steps.ai")
        }
        Button(action: onEdit) {
          Group {
            if ai == nil {
              Label("Edit", systemImage: "slider.horizontal.3")
                .padding(.horizontal, DS.Space.md)
            } else {
              Image(systemName: "slider.horizontal.3").frame(width: 36)
            }
          }
          .font(.subheadline.weight(.semibold))
          .frame(minHeight: 36)
          .overlay(Capsule().strokeBorder(DS.line, lineWidth: 1))
          .contentShape(Capsule())
        }
        .buttonStyle(.plain).foregroundStyle(DS.ink)
        .frame(minWidth: DS.Size.minTap, minHeight: DS.Size.minTap)
        .accessibilityLabel("Edit steps")
        .accessibilityHint("Add or change steps yourself")
        .accessibilityIdentifier("recipe.steps.change")
      }
    }
  }

  private var summary: String {
    var parts = ["\(rows.count) steps"]
    if let water = rows.compactMap(\.target).max() {
      parts.append(RecipeFormat.weight(water, units))
    }
    parts.append(RecipeFormat.clock(totalS))
    return parts.joined(separator: " · ")
  }
}

/// The Start brew card: one row per step, Apple-list style. Time leads, the pour target sits in a
/// trailing pill, and the first line of the instruction is always there; tap to read it all.
struct BrewStepsCard: View {
  let rows: [BrewStepRow]
  let totalS: Int
  let units: UnitPreferences
  let onEdit: () -> Void
  /// "Edit with AI" in the heading.
  var ai: HeaderAI?
  /// Between the heading and the steps.
  var banner: AnyView?
  /// Inside the card, over the first step.
  var inCard: AnyView?
  /// A before/after comparison drawn in place of the steps.
  var changes: [StepChange]?
  @State private var open: Int?

  struct HeaderAI {
    let title: String
    let action: () -> Void
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DS.Space.md) {
      StepsHeader(rows: rows, totalS: totalS, units: units, onEdit: onEdit, ai: ai)
      if let banner { banner }
      VStack(spacing: 0) {
        if let inCard {
          inCard
          Rectangle().fill(DS.line.opacity(0.35)).frame(height: DS.hairline)
        }
        if let changes { StepChangeList(changes: changes, units: units) }
        ForEach(changes == nil ? rows : []) { row in
          let expanded = open == row.id
          Button {
            withAnimation(.snappy(duration: 0.25)) { open = expanded ? nil : row.id }
          } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.md) {
              Text(row.time).font(DS.Font.mono(.subheadline, .semibold))
                .foregroundStyle(DS.accent).frame(width: 44, alignment: .leading)
              VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.body.weight(.semibold)).foregroundStyle(DS.ink)
                if !row.step.instruction.isEmpty {
                  Text(row.step.instruction).font(.subheadline).foregroundStyle(DS.ink2)
                    .lineLimit(expanded ? nil : 1)
                    .multilineTextAlignment(.leading)
                }
              }
              Spacer(minLength: DS.Space.sm)
              if let target = row.target {
                Text(RecipeFormat.weight(target, units))
                  .font(DS.Font.mono(.footnote, .bold)).foregroundStyle(DS.onSignal)
                  .padding(.horizontal, 10).padding(.vertical, 4)
                  .background(DS.signal, in: Capsule())
              }
            }
            .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            RecipeFormat.spokenStep(
              kind: row.step.kind, startOffsetS: row.startS, targetG: row.target, units: units)
          )
          .accessibilityHint(row.step.instruction)
          .accessibilityIdentifier("recipe.step.\(row.index)")
          if row.index < rows.count - 1 {
            Rectangle().fill(DS.line.opacity(0.35)).frame(height: DS.hairline)
              .padding(.leading, DS.Space.lg + 44 + DS.Space.md)
          }
        }
      }
      .background(DS.paper, in: RoundedRectangle(cornerRadius: DS.radius, style: .continuous))
    }
    .padding(.horizontal, DS.Space.lg)
  }
}

/// The AI's sparkle on a filled button: the look's accent where that reads on the fill
/// (orange on Sunday Studio's white), else the button's own label colour.
struct AISpark: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Image(systemName: "sparkles")
      .foregroundStyle(
        AppStyle.current == .sundayStudio && scheme == .dark ? DS.accent : DS.onSignal
      )
      .accessibilityHidden(true)
  }
}
