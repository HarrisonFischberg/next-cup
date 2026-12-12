import NextCupKit
import SwiftData
import SwiftUI

/// The styles for one brew method: every recipe for it, each with what it is, who it is
/// by and its numbers. Picking one opens its Start brew page.
struct MethodStylesView: View {
  let link: DeepLink
  let methodID: UUID
  @Query private var methods: [BrewMethod]
  @State private var buildingOwn = false
  @State private var joking = false
  @Environment(\.dismiss) private var dismiss
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue

  init(link: DeepLink, methodID: UUID) {
    self.link = link
    self.methodID = methodID
    _methods = Query(filter: #Predicate<BrewMethod> { $0.id == methodID })
  }

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  /// Each family's original first, then its versions, then the user's own recipes.
  static func styles(of method: BrewMethod) -> [Recipe] {
    (method.recipes ?? []).sorted {
      ($0.builtInKey == nil ? 1 : 0, $0.family ?? "", $0.isVersion ? 1 : 0, $0.name)
        < ($1.builtInKey == nil ? 1 : 0, $1.family ?? "", $1.isVersion ? 1 : 0, $1.name)
    }
  }

  var body: some View {
    ScrollView {
      if let method = methods.first, method.builtInKey == NespressoJokeView.methodKey {
        nespresso(method)
      } else if let method = methods.first {
        let styles = Self.styles(of: method)
        VStack(alignment: .leading, spacing: DS.Space.lg) {
          VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("Pick a style").font(DS.Font.display).foregroundStyle(DS.ink)
              .dynamicTypeSize(...DS.displayCap).accessibilityAddTraits(.isHeader)
            if !styles.isEmpty {
              Text(styles.count == 1 ? "1 recipe" : "\(styles.count) recipes")
                .font(.subheadline).foregroundStyle(DS.ink2)
            }
          }
          if styles.isEmpty {
            EmptyState(
              title: "No styles yet", message: "Recipes you create for this method show here.")
          }
          ForEach(Array(styles.enumerated()), id: \.element.id) { index, recipe in
            NavigationLink(value: DeepLink.recipe(recipe.id)) { card(recipe, number: index + 1) }
              .buttonStyle(PressableStyle())
              .accessibilityIdentifier("style.\(index + 1)")
          }
          yourStyle
        }
        .padding(DS.Space.lg)
      } else {
        EmptyState(title: "Method not found", message: "This brew method is no longer here.")
      }
    }
    .background(DS.bg)
    .navigationTitle(methods.first?.name ?? link.screenName)
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier(link.identifier)
    .sheet(isPresented: $buildingOwn) {
      RecipeEditorView(target: .new, methodID: methodID) { _ in buildingOwn = false }
    }
  }

  /// Nespresso's only style; it opens the joke, and Back leaves this page too.
  private func nespresso(_ method: BrewMethod) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.lg) {
      Text("Pick a style").font(DS.Font.display).foregroundStyle(DS.ink)
        .dynamicTypeSize(...DS.displayCap).accessibilityAddTraits(.isHeader)
      Button {
        joking = true
      } label: {
        HStack(alignment: .top, spacing: DS.Space.md) {
          Text("1").font(DS.Font.mono(.headline, .bold)).foregroundStyle(DS.onSignal)
            .frame(width: DS.Size.minTap, height: DS.Size.minTap)
            .background(DS.signal, in: Circle())
          VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text("Brew".dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
            Text("Pop in a pod. Press the button.").font(.subheadline).foregroundStyle(DS.ink2)
          }
          Spacer(minLength: 0)
        }
        .padding(DS.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(DS.paper)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
      }
      .buttonStyle(PressableStyle())
      .accessibilityIdentifier("style.1")
    }
    .padding(DS.Space.lg)
    .fullScreenCover(isPresented: $joking) {
      NespressoJokeView(method: method) {
        joking = false
        dismiss()
      }
    }
  }

  /// The last card: build a style from nothing on this method.
  private var yourStyle: some View {
    Button {
      buildingOwn = true
    } label: {
      HStack(spacing: DS.Space.md) {
        Image(systemName: "plus").font(.title2.weight(.semibold)).foregroundStyle(DS.signal)
          .frame(width: 44, height: 44).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("Your Style").font(DS.Font.headline).foregroundStyle(DS.ink)
          Text("Start with a blank recipe.").font(.subheadline).foregroundStyle(DS.ink2)
        }
        Spacer(minLength: 0)
      }
      .padding(DS.Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .panel(DS.paper, dash: [6, 4])
      .contentShape(Rectangle())
    }
    .buttonStyle(PressableStyle())
    .accessibilityIdentifier("style.yours")
  }

  /// One style as its own card, numbered; the whole card opens its Start brew page.
  private func card(_ recipe: Recipe, number: Int) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
        Text(String(format: "%02d", number))
          .font(DS.Font.mono(.subheadline, .bold)).foregroundStyle(DS.accent)
          .accessibilityLabel("Style \(number)")
        Text(recipe.name.dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
          .foregroundStyle(DS.ink2).accessibilityHidden(true)
      }
      if let credit = recipe.credit, !credit.isEmpty {
        Text("By \(credit)").font(.subheadline.weight(.medium)).foregroundStyle(DS.accent)
      }
      if let note = recipe.tuningNote, !note.isEmpty {
        Text(note).font(.subheadline).foregroundStyle(DS.ink2).fixedSize(
          horizontal: false, vertical: true)
      }
      Hairline().opacity(0.5)
      RecipeMeasures(recipe: recipe, units: units)
    }
    .padding(DS.Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .panel(DS.paper)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

/// Keep the same measures in the same order when comparing recipes across both lists.
struct RecipeMeasures: View {
  let recipe: Recipe
  let units: UnitPreferences
  @ScaledMetric(relativeTo: .caption) private var minimumWidth: CGFloat = 54

  private var figures: [(label: String, value: String)] {
    var values = [
      (label: "Dose", value: RecipeFormat.weight(recipe.doseG, units)),
      (label: "Water", value: RecipeFormat.weight(recipe.waterG, units)),
    ]
    if let ratio = BrewMath.ratioLabel(
      BrewMath.ratio(
        doseG: recipe.doseG, waterG: recipe.waterG, iceG: recipe.includesIce ? recipe.iceG : nil))
    {
      values.append(("Ratio", ratio))
    }
    if let tempC = recipe.tempC {
      values.append(("Temp", RecipeFormat.temperature(tempC, units)))
    }
    if let seconds = recipe.totalTimeS { values.append(("Time", RecipeFormat.clock(seconds))) }
    return values
  }

  var body: some View {
    LazyVGrid(
      columns: [
        GridItem(.adaptive(minimum: minimumWidth), spacing: DS.Space.xs, alignment: .leading)
      ],
      alignment: .leading, spacing: DS.Space.sm
    ) {
      ForEach(figures, id: \.label) { item in
        VStack(alignment: .leading, spacing: 2) {
          Text(item.label).font(.caption).foregroundStyle(DS.ink2)
          Text(item.value).font(DS.Font.mono(.footnote, .semibold)).foregroundStyle(DS.ink)
            .lineLimit(1).minimumScaleFactor(0.75)
        }
      }
    }
    // One spoken line: a card that combines its children drops the cells of a lazy grid.
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(figures.map { "\($0.label) \($0.value)" }.joined(separator: ", "))
  }
}
