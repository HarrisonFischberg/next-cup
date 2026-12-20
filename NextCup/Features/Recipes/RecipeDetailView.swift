import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S07, Recipe setup: a poster with the recipe's brewer and the numbers calculated from the
/// dose, then beans, the dose, the grind and the amount on tiles, the steps and Start brew.
/// Scaling is a view of the recipe; nothing is saved by it.
struct RecipeDetailView: View {
  let link: DeepLink
  @Query private var matches: [Recipe]

  init(link: DeepLink, recipeID: UUID) {
    self.link = link
    _matches = Query(filter: #Predicate<Recipe> { $0.id == recipeID })
  }

  var body: some View {
    Group {
      if let recipe = matches.first {
        RecipeDetailContent(recipe: recipe)
      } else {
        ScrollView {
          EmptyState(
            title: "Recipe not found",
            message: "This recipe is no longer in your library. Open Recipes to pick another.")
        }
      }
    }
    .background(DS.bg)
    .navigationTitle(matches.first?.name ?? "Recipe")
    .toolbar(removing: .title)
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier(link.identifier)
  }
}

private struct RecipeDetailContent: View {
  let recipe: Recipe
  @State private var scaledDoseG: Double?
  @State private var timerSetup: TimerSetup?
  @State private var startFailed = false
  @State private var editor: RecipeEditorTarget?
  /// A recipe saved from "Change steps", opened on top so the user brews it next.
  @State private var savedCopy: UUID?
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue
  @Environment(\.dynamicTypeSize) private var dts
  @Environment(AppRouter.self) private var router: AppRouter?
  @Query private var grinders: [Grinder]
  @Query(sort: \Bean.name) private var allBeans: [Bean]
  @State private var beanID: UUID?
  @State private var blend: [DraftBean] = []
  @State private var addingBean = false
  /// Brew again came with a bean that is finished or gone: none is picked in its place.
  @State private var keepsNoBean = false
  @State private var grindSetting = ""
  @State private var repeatSourceID: UUID?
  @AppStorage(BrewFormModel.lastGrinderKey) private var lastGrinderID = ""
  @AppStorage(BrewYield.unitKey) private var yieldUnit = BrewYield.defaultUnit.rawValue
  /// The amount turned to on the wheel, in `yieldUnit`; nil keeps the recipe's dose.
  @State private var yieldAmount: Double?
  /// The dose the amount set; typing another dose lets the amount go.
  @State private var yieldDoseG: Double?
  @State private var tuning: BrewSizeAI.Tuning?
  @State private var tuningFailed = false
  /// A keyed cloud provider gets the batch only after this tap; Apple's model needs none.
  @State private var tuningRequested = false
  /// The user's size of this brewer; empty until picked, and then the common size is assumed.
  @AppStorage private var brewerSizeID: String
  /// The dose a brew too big for the brewer was brought down to, and the sentence saying so.
  @State private var capped: (doseG: Double, note: String)?
  @Environment(\.modelContext) private var context
  /// This recipe before "Edit with AI" changed it in place, for Undo.
  @State private var beforeRevision: RecipeDraft?
  @State private var revisionFailed: String?

  init(recipe: Recipe) {
    self.recipe = recipe
    _brewerSizeID = AppStorage(
      wrappedValue: "", BrewerCapacity.storageKey(recipe.method?.builtInKey ?? ""))
  }

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  private var doseG: Double { scaledDoseG ?? recipe.doseG }

  /// The finished coffee asked for, in grams (1 ml of coffee weighs about 1 g).
  private var yieldG: Double? {
    yieldAmount.map { $0 * yieldMeasure.millilitres }
  }

  private var yieldMeasure: BrewYield { BrewYield(rawValue: yieldUnit) ?? .ml }

  /// The amount wheel: the amount picked, or the stop nearest what the recipe makes
  /// at the currently selected dose, including ice where applicable.
  private var shownYield: Binding<Double> {
    Binding(
      get: {
        yieldAmount
          ?? yieldMeasure.nearestCup(for: scaled?.recipe ?? recipe.scalable)
          ?? yieldMeasure.options[0]
      },
      set: { yieldAmount = $0 })
  }

  /// One tap on the dose stepper: 0.5 g, or 0.05 oz when the units are ounces.
  private var stepG: Double { units.grams(fromDisplayWeight: units.weight == .grams ? 0.5 : 0.05) }

  private var scaled: ScaledRecipe? {
    try? RecipeScaler.scale(recipe.scalable, toDose: doseG)
  }

  /// The recipe at the dose chosen here, the way the timer would run it before fitting.
  private var brewDraft: RecipeDraft {
    RecipeEditorService.draft(from: recipe, scaledTo: doseG, tuning: tuning, name: recipe.name)
  }

  private var brewerFit: BrewerFit? {
    _ = brewerSizeID  // read so a new size redraws the page
    return BrewerFit.current(recipe.method?.builtInKey)
  }

  /// `brewDraft` changed to fit the user's brewer, as the timer will run it; nil when it fits.
  private var fitted: (draft: RecipeDraft, note: String)? {
    _ = brewerSizeID  // read so a new size redraws the page
    let plan = BrewEngine.plan(brewDraft, methodKey: recipe.method?.builtInKey)
    return plan.note.map { (plan.draft, $0) }
  }

  /// A brew that only fits smaller takes that dose here, so every number on the page is
  /// the brew that will be made.
  private func capDose() {
    guard let fitted, fitted.draft.doseG < doseG - 0.01 else { return }
    capped = (fitted.draft.doseG, fitted.note)
    scaledDoseG = fitted.draft.doseG
  }

  private var fitNote: String? {
    fitted?.note ?? capped.flatMap { abs($0.doseG - doseG) < 0.01 ? $0.note : nil }
  }

  var body: some View {
    let steps = recipe.orderedSteps
    ScrollView {
      VStack(alignment: .leading, spacing: DS.Space.lg) {
        poster
        VStack(alignment: .leading, spacing: DS.Space.md) {
          nextCupNote
          if startFailed {
            StateBanner(kind: .error, message: "This recipe cannot be timed. Check its steps.")
          }
          if let revisionFailed { StateBanner(kind: .error, message: revisionFailed) }
          VStack(alignment: .leading, spacing: 0) {
            if brewerFit != nil {
              brewerRow
              Hairline().opacity(0.4).padding(.horizontal, DS.Space.lg)
            }
            beansRow
          }
          .panel(DS.paper)
          doseControls
          grinderRow
          yieldControls
          // Under the amount, never over it: a line that comes and goes above the + would
          // move it from under the finger.
          if let fitNote {
            Label(fitNote, systemImage: "checkmark.circle")
              .font(.footnote).foregroundStyle(DS.ink)
              .accessibilityIdentifier("recipe.fit")
          }
          if let notes = scaled?.notes, scaledDoseG != nil, !notes.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
              ForEach(notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(DS.ink2) }
            }
            .accessibilityElement(children: .combine)
          }
        }
        .padding(.horizontal, DS.Space.lg)
        stepPreview(steps)
        credit.padding(.horizontal, DS.Space.lg)
      }
      .padding(.bottom, DS.Space.lg)
      .dialPopups()
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !steps.isEmpty {
        VStack(spacing: DS.Space.sm) {
          if let beforeRevision {
            SteelToast(message: "Steps changed by AI", actionTitle: "Undo") {
              undoRevision(beforeRevision)
            }
            .accessibilityIdentifier("recipe.revise.undo")
          }
          SteelButton(title: "Start brew", action: startBrew)
            .accessibilityIdentifier("recipe.start")
        }
        .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
        .background(DS.bg, ignoresSafeAreaEdges: .bottom)
        .overlay(alignment: .top) { Hairline().opacity(0.5) }
      }
    }
    .navigationDestination(item: $timerSetup) { TimerView(setup: $0) }
    .onChange(of: doseG, initial: true) { capDose() }
    .onChange(of: brewerSizeID) { capDose() }
    #if DEBUG
      // Screenshots: `-autoStartBrew` goes straight on to the timer.
      .task {
        if ProcessInfo.processInfo.arguments.contains("-autoStartBrew"), timerSetup == nil {
          // Once the push that brought this page has settled.
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          startBrew()
        }
      }
    #endif
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          if recipe.builtInKey == nil {
            Button("Edit", systemImage: "pencil") { editor = .edit(recipe.id) }
          }
          Button(
            recipe.builtInKey == nil ? "Duplicate" : "Customize",
            systemImage: recipe.builtInKey == nil ? "plus.square.on.square" : "slider.horizontal.3"
          ) { editor = .copy(recipe.id) }
          ShareLink(item: recipe.shareText(units)) {
            Label("Share", systemImage: "square.and.arrow.up")
          }
        } label: {
          Label("Recipe actions", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("recipe.menu")
      }
    }
    .sheet(item: $editor) { target in
      RecipeEditorView(target: target) { saved in
        editor = nil
        // Only a "Change steps" copy opens on top; Customize keeps the user where they were.
        if case .prepared = target, let saved { savedCopy = saved.id }
      }
    }
    .navigationDestination(item: $savedCopy) { id in
      RecipeDetailView(link: .recipe(id), recipeID: id)
    }
  }

  // MARK: Sections

  /// The poster: the method, the name and the numbers beside the brewer's drawing, on the
  /// second colour from edge to edge and up under the bar.
  private var poster: some View {
    let stacked = dts.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.md))
      : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.sm))
    return VStack(alignment: .leading, spacing: DS.Space.md) {
      layout {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
          if let method = recipe.method?.name {
            Text(method).font(.subheadline.weight(.bold)).foregroundStyle(DS.accent)
          }
          Text(recipe.name.dsTitle).font(DS.Font.pageTitle).foregroundStyle(DS.ink)
            .dynamicTypeSize(...DS.displayCap).lineLimit(3).minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !stacked {
          BrewHero(
            glyph: recipe.method?.glyph ?? .cup, methodKey: recipe.method?.builtInKey,
            role: .setup, size: 112)
        }
      }
      Hairline().opacity(0.45)
      calculated
    }
    .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm).padding(.bottom, DS.Space.xl)
    .background {
      // Reaches far above the page so the bar and the status bar sit on it too.
      UnevenRoundedRectangle(
        bottomLeadingRadius: DS.radius, bottomTrailingRadius: DS.radius, style: .continuous
      )
      .fill(DS.kraft).padding(.top, -1000)
    }
  }

  /// On a Next Cup, which brew it came from and what the AI changed. Start brew shows no
  /// tuning note for other recipes.
  @ViewBuilder private var nextCupNote: some View {
    if recipe.isNextCup, let note = recipe.tuningNote, !note.isEmpty {
      VStack(alignment: .leading, spacing: DS.Space.sm) {
        Kicker("What the AI changed", color: DS.ink2).accessibilityAddTraits(.isHeader)
        Text(note).font(.subheadline).foregroundStyle(DS.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
          .accessibilityIdentifier("recipe.nextCupNote")
      }
      .padding(DS.Space.md)
      .panel(DS.paper)
    }
  }

  /// The brewer's size and what it holds, changed here with one tap, and what was changed
  /// in the recipe so it fits. Nothing for brewers without sizes.
  @ViewBuilder private var brewerRow: some View {
    if let fit = brewerFit, let key = recipe.method?.builtInKey {
      VStack(alignment: .leading, spacing: 0) {
        Menu {
          Picker(
            "Brewer size", selection: Binding(get: { fit.size.id }, set: { brewerSizeID = $0 })
          ) {
            ForEach(BrewerCapacity.sizes(for: key)) { Text($0.name).tag($0.id) }
          }
        } label: {
          HStack(spacing: DS.Space.sm) {
            if !dts.isAccessibilitySize {
              Image(systemName: "cup.and.saucer").foregroundStyle(DS.accent)
                .frame(width: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text(fit.size.name).font(DS.Font.headline).foregroundStyle(DS.ink)
              Text(BrewerSizeQuestion.holds(fit.size, methodKey: key)).font(.footnote)
                .foregroundStyle(DS.ink2)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold))
              .foregroundStyle(DS.ink2).accessibilityHidden(true)
          }
          .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
          .frame(maxWidth: .infinity, minHeight: DS.Size.primary)
          .contentShape(Rectangle())
        }
        .accessibilityLabel("Brewer size")
        .accessibilityValue(fit.size.name)
        .accessibilityIdentifier("recipe.brewerSize")
      }
    }
  }

  private var beans: [Bean] { allBeans.filter { $0.status == .inUse } }
  private var grinder: Grinder? { grinders.first { $0.id.uuidString == lastGrinderID } }

  /// Which beans; the bean's last grind comes back with it.
  private var beansRow: some View {
    let chosen = beans.first { $0.id == beanID }
    let shares = BlendShares.percentages(parts: blend.map(\.grams))
    let selection =
      blend.isEmpty
      ? chosen?.name
      : zip(blend, shares).map { part, share in
        "\(part.name) \(share.formatted(.number.precision(.fractionLength(0...1))))%"
      }.joined(separator: " · ")
    return Menu {
      ForEach(beans) { bean in
        Button(bean.roaster.map { "\(bean.name) · \($0.name)" } ?? bean.name) { choose(bean) }
      }
      Button("No beans") {
        blend = []
        keepsNoBean = true
        beanID = nil
        grindSetting = recipeGrind ?? ""
      }
      Divider()
      Button("Add new beans", systemImage: "plus") { addingBean = true }
        .accessibilityIdentifier("recipe.addBean")
    } label: {
      HStack(spacing: DS.Space.sm) {
        // At accessibility sizes the name needs the whole row.
        if !dts.isAccessibilitySize {
          Image(systemName: "leaf.fill").foregroundStyle(DS.accent).frame(width: 24)
            .accessibilityHidden(true)
        }
        Text(selection ?? (beans.isEmpty ? "Add beans (optional)" : "Choose beans (optional)"))
          .font(DS.Font.headline).foregroundStyle(selection == nil ? DS.ink2 : DS.ink)
          .multilineTextAlignment(.leading).minimumScaleFactor(0.7)
          .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold))
          .foregroundStyle(DS.ink2).accessibilityHidden(true)
      }
      .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
      .frame(maxWidth: .infinity, minHeight: DS.Size.primary)
      .contentShape(Rectangle())
    }
    .accessibilityLabel("Beans")
    .accessibilityValue(selection ?? "None chosen")
    .accessibilityIdentifier("recipe.beans")
    // Same sheet as the Beans tab +; Cancel leaves the current pick alone.
    .sheet(isPresented: $addingBean) {
      BeanEditorView(target: .new, onSaved: { choose($0) }) { addingBean = false }
    }
    .onAppear {
      if let again = router?.startAgain {
        apply(again)
      } else if let id = router?.startBeanID, let bean = beans.first(where: { $0.id == id }) {
        router?.startBeanID = nil
        choose(bean)
      } else if beanID == nil, !keepsNoBean, recipe.isNextCup {
        let parts = recipe.nextCupBeans(in: beans)
        if let bean = beans.first(where: { $0.id == parts.first?.beanID }) {
          choose(bean)
          if parts.count > 1 { blend = parts }
        }
      } else if beanID == nil, !keepsNoBean, let first = beans.first {
        choose(first)
      }
    }
    // Brew again on the recipe this page already shows.
    .onChange(of: router?.startAgain) { _, again in
      if let again { apply(again) }
    }
  }

  /// The grind on the user's grinder, with the guide's starting point and the short tuning rule.
  @ViewBuilder private var grinderRow: some View {
    if let grinder {
      let guide = GrinderGuide.find(grinder.name)
      let method = GrinderGuide.method(forMethodNamed: recipe.method?.name)
      let recommended = recipeGrind ?? method.flatMap { guide?.recommended(for: $0) }
      VStack(alignment: .leading, spacing: 0) {
        tileTitle("Grind · \(grinder.name)")
        GrindWheel(
          setting: $grindSetting, grinderName: grinder.name, identifier: "recipe.grindSetting")
        if let recommended, let guide {
          Text(
            "Start at \(recommended) \(guide.unitLabel)  ·  Finer if sour  ·  Coarser if bitter"
          )
          .font(.footnote).foregroundStyle(DS.ink2)
          .padding(.horizontal, DS.Space.md).padding(.bottom, DS.Space.md)
          .accessibilityIdentifier("recipe.grindRecommended")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .tile()
      .onAppear { if grindSetting.isEmpty, let recommended { grindSetting = recommended } }
    }
  }

  /// The name of a tile, over its stepper.
  private func tileTitle(_ title: String) -> some View {
    Text(title).font(.subheadline.weight(.bold)).foregroundStyle(DS.ink)
      .padding([.horizontal, .top], DS.Space.md)
      .accessibilityAddTraits(.isHeader)
  }

  /// "How much coffee?": an amount in oz, cups or ml sets the dose at the recipe's ratio,
  /// then the AI in Settings tunes temperature, time and grind for that batch.
  private var yieldControls: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: DS.Space.sm) {
        Text("Brewed coffee").font(.subheadline.weight(.bold)).foregroundStyle(DS.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: DS.Space.sm)
        // Tap buttons, not a wheel: a scroll past the card cannot change the unit.
        Picker("Unit", selection: $yieldUnit) {
          ForEach(BrewYield.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented).fixedSize()
        .accessibilityIdentifier("recipe.yield.unit")
      }
      .padding([.horizontal, .top], DS.Space.md)
      // Until it is stepped, the amount rests on what the recipe makes and the recipe's
      // dose stands.
      let amounts = yieldMeasure.options
      let names = amounts.map { $0.formatted(.number.precision(.fractionLength(0...1))) }
      DialStepper(
        title: "How much coffee", options: names,
        selection: Binding(
          get: { names[amounts.firstIndex(of: shownYield.wrappedValue) ?? 0] },
          set: { shownYield.wrappedValue = amounts[names.firstIndex(of: $0) ?? 0] }),
        unit: yieldMeasure.title, identifier: "recipe.yield")
      if yieldG != nil, let current = scaled?.recipe { pourLine(current) }
      if yieldG != nil { tuningRow }
    }
    .tile()
    .onChange(of: yieldAmount) { applyYield() }
    .onChange(of: yieldUnit) { old, new in
      // The amount carries over to the new unit, to the wheel's nearest stop.
      let ml = yieldAmount.map { $0 * (BrewYield(rawValue: old) ?? .ml).millilitres }
      yieldAmount = ml.flatMap { (BrewYield(rawValue: new) ?? .ml).nearest(toMillilitres: $0) }
      applyYield()
    }
    .onChange(of: doseG) { _, dose in
      // A dose typed or stepped by hand lets the amount (and its tuning) go.
      if let yieldDoseG, abs(dose - yieldDoseG) > 0.01 {
        self.yieldDoseG = nil
        yieldAmount = nil
      }
    }
    .task(id: TuningTrigger(doseG: yieldDoseG, requested: tuningRequested)) { await tune() }
  }

  /// The amount is what ends up in the cup, so say how much to pour for it and why it is more.
  @ViewBuilder private func pourLine(_ current: ScalableRecipe) -> some View {
    if let cup = BrewMath.cupG(waterG: current.totalWaterG, doseG: current.doseG) {
      let kept = current.totalWaterG - cup
      Text(
        kept > 0.5
          ? "Pour \(RecipeFormat.weight(current.totalWaterG, units)) of water. The grounds keep "
            + "about \(RecipeFormat.weight(kept, units)), so the rest is what reaches your cup."
          : "Pour \(RecipeFormat.weight(current.totalWaterG, units)); that is what reaches your cup."
      )
      .font(.footnote).foregroundStyle(DS.ink2)
      .padding(.horizontal, DS.Space.md).padding(.bottom, DS.Space.sm)
      .accessibilityIdentifier("recipe.yield.pour")
    }
  }

  @ViewBuilder private var tuningRow: some View {
    let symbol =
      tuning == nil ? (tuningFailed ? "info.circle" : "sparkles") : "checkmark.seal.fill"
    HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
      Image(systemName: symbol).foregroundStyle(DS.accent).frame(width: 28)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        if let tuning {
          Text(
            "\(tuning.source) tuned it: \(RecipeFormat.temperature(tuning.tempC, units))  ·  "
              + "\(RecipeFormat.clock(tuning.totalTimeS))  ·  grind \(tuning.grind)"
          )
          .font(.footnote.weight(.semibold)).foregroundStyle(DS.ink)
          if !tuning.note.isEmpty {
            Text(tuning.note).font(.footnote).foregroundStyle(DS.ink2)
          }
        } else if let provider = BrewSizeAI.cloudProviderTitle, !tuningRequested, !tuningFailed {
          Text("Dose and water follow the recipe's ratio.")
            .font(.footnote).foregroundStyle(DS.ink2)
          Button("Tune time, temperature and grind with \(provider)") {
            tuningRequested = true
          }
          .font(.footnote.weight(.semibold)).foregroundStyle(DS.accent)
          .accessibilityHint("Sends the recipe name, brewer and these numbers to \(provider)")
          .accessibilityIdentifier("recipe.yield.tune")
        } else if tuningFailed || !BrewSizeAI.isAvailable {
          if let hint = BrewEngine.batchGrindHint(
            recipeDoseG: recipe.doseG, doseG: doseG, isPourOver: recipe.method?.style == .pourOver)
          {
            Text(hint).font(.footnote.weight(.semibold)).foregroundStyle(DS.ink)
              .accessibilityIdentifier("recipe.yield.grindHint")
          }
          Text(
            "Dose and water follow the recipe's ratio. Add a key in Settings > AI to tune time, "
              + "temperature and grind too."
          )
          .font(.footnote).foregroundStyle(DS.ink2)
        } else {
          Text("Tuning time, temperature and grind…").font(.footnote).foregroundStyle(DS.ink2)
        }
      }
      Spacer(minLength: 0)
      if tuning == nil, !tuningFailed, BrewSizeAI.isAvailable,
        BrewSizeAI.cloudProviderTitle == nil || tuningRequested
      {
        ProgressView()
      }
    }
    .padding(.horizontal, DS.Space.md).padding(.bottom, DS.Space.md)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("recipe.yield.tuning")
  }

  /// Sets the dose that makes the amount asked for; water and steps follow it.
  private func applyYield() {
    tuning = nil
    tuningFailed = false
    tuningRequested = false
    let ratio = BrewMath.ratio(
      doseG: recipe.doseG, waterG: recipe.waterG,
      iceG: recipe.includesIce ? recipe.iceG : nil)
    guard let yieldG, let dose = BrewMath.dose(forYieldG: yieldG, ratio: ratio) else {
      yieldDoseG = nil
      return
    }
    let rounded = (dose * 10).rounded() / 10
    yieldDoseG = rounded
    scaledDoseG = abs(rounded - recipe.doseG) < 0.0001 ? nil : rounded
  }

  /// Waits for the wheel to settle, then asks the AI; a failure keeps the ratio's numbers.
  /// A keyed cloud provider is asked only after the tap (`tuningRequested`).
  private func tune() async {
    guard let yieldDoseG, let yieldG, BrewSizeAI.isAvailable else { return }
    let needsTap = BrewSizeAI.cloudProviderTitle != nil
    guard !needsTap || tuningRequested else { return }
    if !needsTap { try? await Task.sleep(for: .milliseconds(800)) }
    guard !Task.isCancelled, let scaled else { return }
    let payload = BrewSizeAI.payload(
      recipe: recipe.name, method: recipe.method?.name, recipeDoseG: recipe.doseG,
      doseG: yieldDoseG, waterG: scaled.recipe.totalWaterG, yieldG: yieldG,
      tempC: recipe.tempC, totalTimeS: recipe.totalTimeS)
    do {
      let answer = try await BrewSizeAI.tune(payload)
      guard !Task.isCancelled else { return }
      tuning = answer
    } catch {
      if !Task.isCancelled { tuningFailed = true }
    }
  }

  /// Dose: the same stepper row as the grind and the amount. Water and ratio follow it below.
  private var doseControls: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Reset sits beside the title, so it comes and goes without moving what is below.
      HStack(alignment: .firstTextBaseline) {
        tileTitle("Coffee dose")
        Spacer(minLength: DS.Space.sm)
        if scaledDoseG != nil {
          Button("Reset to \(RecipeFormat.weight(recipe.doseG, units))") { scaledDoseG = nil }
            .font(.footnote.weight(.semibold)).foregroundStyle(DS.signal)
            .padding([.horizontal, .top], DS.Space.md)
            // A full-size tap target that takes no more room than the title's line.
            .padding(.bottom, DS.Space.md).contentShape(Rectangle())
            .padding(.bottom, -DS.Space.md)
            .accessibilityLabel("Reset to recipe \(RecipeFormat.weight(recipe.doseG, units))")
            .accessibilityIdentifier("recipe.dose.reset")
        }
      }
      let doses = doseStops
      let names = doses.map { RecipeFormat.weight($0, units, withSymbol: false) }
      DialStepper(
        title: "Dose", options: names,
        selection: Binding(
          get: { RecipeFormat.weight(doseG, units, withSymbol: false) },
          set: { name in
            guard let i = names.firstIndex(of: name) else { return }
            scaledDoseG = abs(doses[i] - recipe.doseG) < 0.0001 ? nil : doses[i]
          }),
        unit: units.weightSymbol, identifier: "stepper.dose.value")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .tile()
  }

  /// The dose stepper's stops: every step up to twice the dose (at least 100 g), plus the
  /// dose itself when it falls between them, so − and + move from where it is.
  private var doseStops: [Double] {
    let grid = stride(from: stepG, through: max(100, doseG * 2), by: stepG)
      .map { ($0 * 100).rounded() / 100 }
    var seen = Set<String>()
    return (grid + [doseG]).sorted()
      .filter { seen.insert(RecipeFormat.weight($0, units, withSymbol: false)).inserted }
  }

  private var grindLabel: String {
    let setting = grindSetting.trimmingCharacters(in: .whitespaces)
    guard !setting.isEmpty else { return "—" }
    guard let unit = GrindWheel.unit(for: GrinderGuide.find(grinder?.name)) else { return setting }
    return "\(setting) \(unit)"
  }

  /// The current brew settings on the poster. Editing happens below.
  private var calculated: some View {
    let current = scaled?.recipe ?? recipe.scalable
    let ratio = BrewMath.ratioLabel(
      BrewMath.ratio(
        doseG: current.doseG, waterG: current.waterG,
        iceG: current.includesIce ? current.iceG : nil))
    let temperature = (tuning?.tempC ?? recipe.tempC).map { RecipeFormat.temperature($0, units) }
    let time = recipe.totalTimeS.map {
      RecipeFormat.clock(
        RecipeTiming.scaled($0, by: recipe.timingFactor(doseG: doseG, tuning: tuning)))
    }
    var figures: [BrewFigure] = [
      ("recipe.dose", "Dose", RecipeFormat.weight(current.doseG, units)),
      ("recipe.grind", "Grind", grindLabel),
      (
        "recipe.water", current.includesIce ? "Hot water" : "Water",
        RecipeFormat.weight(current.waterG, units)
      ),
      ("recipe.temperature", "Temp", temperature ?? "—"),
      ("recipe.time", "Time", time ?? "—"),
      ("recipe.ratio", "Ratio", ratio ?? "—"),
    ]
    if current.includesIce, let ice = current.iceG {
      figures.append(("recipe.ice", "Ice", RecipeFormat.weight(ice, units)))
    }
    // Give each pair its natural width before wrapping into balanced rows.
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 0) {
        ForEach(figures, id: \.id) { figure in
          if figure.id != "recipe.dose" { Spacer(minLength: DS.Space.sm) }
          brewFigure(figure).fixedSize()
        }
      }
      figureGrid(figures, columns: 3)
      figureGrid(figures, columns: 2)
      VStack(alignment: .leading, spacing: DS.Space.sm) {
        ForEach(figures, id: \.id) { figure in brewFigure(figure) }
      }
    }
  }

  private typealias BrewFigure = (id: String, label: String, value: String)

  private func figureGrid(_ figures: [BrewFigure], columns: Int) -> some View {
    Grid(alignment: .topLeading, horizontalSpacing: DS.Space.lg, verticalSpacing: DS.Space.sm) {
      ForEach(Array(stride(from: 0, to: figures.count, by: columns)), id: \.self) { start in
        GridRow {
          ForEach(figures[start...].prefix(columns), id: \.id) { figure in
            brewFigure(figure).fixedSize()
          }
        }
      }
    }
  }

  private func brewFigure(_ figure: BrewFigure) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(figure.label).font(.caption.weight(.medium)).foregroundStyle(DS.onKraft.opacity(0.85))
      Text(figure.value).font(DS.Font.data).foregroundStyle(DS.onKraft)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(figure.id)
  }

  /// The steps as one card of rows: time, step, the pour target and the first line of
  /// its instruction, with a quiet Edit next to the heading.
  @ViewBuilder private func stepPreview(_ steps: [RecipeStep]) -> some View {
    if steps.isEmpty {
      VStack(alignment: .leading, spacing: DS.Space.sm) {
        Text("Add a step to start the brew timer.").font(.body).foregroundStyle(DS.ink2)
        Button("Add steps", action: changeSteps)
          .font(.headline).foregroundStyle(DS.accent)
          .frame(minHeight: DS.Size.minTap)
          .accessibilityIdentifier("recipe.addSteps")
      }
      .padding(.horizontal, DS.Space.lg)
    } else {
      StepsAIEditor(
        draft: fitted?.draft ?? brewDraft, method: recipe.method, grinderName: grinder?.name,
        units: units, onEdit: changeSteps, accept: useRevision)
    }
  }

  /// One of the user's own recipes at its own size is changed in place; anything else
  /// (a built-in, or a different size) becomes a new recipe.
  private var editsInPlace: Bool { recipe.builtInKey == nil && scaledDoseG == nil }

  private func changeSteps() {
    if editsInPlace {
      editor = .edit(recipe.id)
      return
    }
    let size =
      yieldAmount.map {
        "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(yieldMeasure.title)"
      } ?? (scaledDoseG == nil ? "mine" : "\(RecipeFormat.weight(doseG, units)) dose")
    // The copy starts from the steps shown here, fitted to the brewer.
    var draft = fitted?.draft ?? brewDraft
    draft.name = "\(recipe.name) (\(size))"
    editor = .prepared(draft)
  }

  /// The AI's revised steps become the recipe to brew. One of the user's own recipes at its
  /// own size is changed in place, with Undo; anything else (a built-in, or another size)
  /// is saved as a new recipe that opens on top, and the original stays.
  private func useRevision(_ review: RecipeReviewAI.Review) {
    let service = RecipeEditorService(store: Store(context: context))
    var draft = review.draft
    // In place only when the steps shown were the recipe's own: a batch tuning or a fit to
    // the brewer is for this brew, and must not be written into the recipe unseen.
    let inPlace = editsInPlace && tuning == nil && fitted == nil
    let before = inPlace ? service.draft(from: recipe, asCopy: false) : nil
    draft.sourceID = before?.sourceID
    if before == nil { draft.name = RecipeReviewAI.revisedName(recipe.name) }
    switch service.save(draft) {
    case .failure(let failure):
      revisionFailed = failure.message
    case .success(let saved):
      revisionFailed = nil
      guard let before else {
        savedCopy = saved.id
        return
      }
      beforeRevision = before
      Task {
        try? await Task.sleep(for: .seconds(8))
        if !Task.isCancelled, beforeRevision == before { beforeRevision = nil }
      }
    }
  }

  private func undoRevision(_ before: RecipeDraft) {
    beforeRevision = nil
    if case .failure(let failure) = RecipeEditorService(store: Store(context: context)).save(before)
    {
      revisionFailed = failure.message
    }
  }

  @ViewBuilder private var credit: some View {
    if let credit = recipe.credit, !credit.isEmpty {
      if let url = recipe.creditURL {
        Link("Recipe credit: \(credit)", destination: url)
          .font(.footnote).foregroundStyle(DS.ink).frame(minHeight: DS.Size.minTap)
      } else {
        Text("Recipe credit: \(credit)").font(.footnote).foregroundStyle(DS.ink2)
      }
    }
  }

  // MARK: Actions

  /// Picks a bean and brings back its last grind, so the setup starts where it left off.
  /// The recipe's own grind (from Create with AI), when it was written for this grinder.
  private var recipeGrind: String? {
    guard let setting = recipe.grindSetting, let grinder else { return nil }
    if let name = recipe.grinderName, name.caseInsensitiveCompare(grinder.name) != .orderedSame {
      return nil
    }
    return setting
  }

  /// The bean's last grind on this recipe wins, then the recipe's own, then the bean's last.
  private func choose(_ bean: Bean) {
    blend = []
    beanID = bean.id
    let brews = (bean.brewUses ?? []).compactMap(\.brew)
      .filter { !($0.grindSetting ?? "").isEmpty }
    // A Next Cup rewritten since the last brew on it wins over that brew: its grind is the point.
    let onRecipe = brews.filter {
      $0.recipe?.id == recipe.id && (!recipe.isNextCup || $0.date > recipe.updatedAt)
    }
    .max { $0.date < $1.date }
    let last = brews.max { $0.date < $1.date }
    grindSetting = onRecipe?.grindSetting ?? recipeGrind ?? last?.grindSetting ?? grindSetting
  }

  /// Brew again: the saved brew's bean, dose, grind and grinder. A bean that is finished or
  /// deleted leaves none picked, and a deleted grinder keeps the current one.
  private func apply(_ again: BrewAgainStart) {
    router?.startAgain = nil
    repeatSourceID = again.repeatSourceID
    if let bean = beans.first(where: { $0.id == again.beanID }) {
      choose(bean)
    } else {
      beanID = nil
    }
    blend = again.blend
    keepsNoBean = beanID == nil
    if let dose = again.doseG, dose > 0 {
      scaledDoseG = abs(dose - recipe.doseG) < 0.0001 ? nil : dose
    }
    if let id = again.grinderID, grinders.contains(where: { $0.id == id }) {
      lastGrinderID = id.uuidString
    }
    if !again.grindSetting.isEmpty { grindSetting = again.grindSetting }
  }

  private func startBrew() {
    do {
      var setup = try TimerPlanBuilder.setup(for: recipe, doseG: doseG, tuning: tuning)
      if let bean = beans.first(where: { $0.id == beanID }) {
        setup.beanID = bean.id
        setup.beanName = bean.name
      }
      setup.repeatSourceID = repeatSourceID
      setup.blend = blend
      setup.grinderID = grinder?.id
      setup.grindSetting = grindSetting.trimmingCharacters(in: .whitespaces)
      timerSetup = setup
      startFailed = false
    } catch {
      startFailed = true
    }
  }

}

/// One step on a vertical timeline: a dot on a line, the time, the name, an optional
/// detail and an optional value on the right. Live steps fill the dot in the accent;
/// past ones dim.
struct TimelineRow: View {
  let time: String
  let name: String
  var detail: String?
  var trailing: String?
  var state: RowState = .upcoming
  var isLast = false
  @Environment(\.dynamicTypeSize) private var dts

  var body: some View {
    let live = state == .live
    let dim = state == .done
    HStack(alignment: .top, spacing: DS.Space.md) {
      VStack(spacing: 0) {
        Circle().strokeBorder(live || dim ? DS.signal : DS.line, lineWidth: 2)
          .background(Circle().fill(live ? DS.signal : (dim ? DS.signal.opacity(0.35) : .clear)))
          .frame(width: 12, height: 12).padding(.top, 5)
        if !isLast {
          Rectangle().fill(DS.line.opacity(0.5)).frame(width: 1.5).frame(maxHeight: .infinity)
        }
      }
      .accessibilityHidden(true)
      let layout =
        dts.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Space.md))
      layout {
        Text(time).font(DS.Font.mono(.subheadline, .semibold))
          .foregroundStyle(dim ? DS.ink2 : DS.ink).frame(minWidth: 44, alignment: .leading)
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(live ? .body.weight(.bold) : .body.weight(.semibold))
            .foregroundStyle(dim ? DS.ink2 : DS.ink)
          if let detail {
            Text(detail).font(.subheadline).foregroundStyle(DS.ink2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        if !dts.isAccessibilitySize { Spacer(minLength: DS.Space.sm) }
        if let trailing {
          Text(trailing).font(DS.Font.mono(.subheadline, .semibold))
            .foregroundStyle(dim ? DS.ink2 : DS.ink)
        }
      }
      .padding(.bottom, isLast ? 0 : DS.Space.md)
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(live ? .isSelected : [])
  }
}

extension Recipe {
  /// Built-in versions share a key prefix: "cone-balanced" and "cone-balanced/strong".
  var family: String? { builtInKey?.split(separator: "/").first.map(String.init) }
  var isVersion: Bool { builtInKey?.contains("/") == true }
}

/// What restarts the batch tuning: a new dose from the wheel, or the tap that sends it.
private struct TuningTrigger: Equatable {
  var doseG: Double?
  var requested: Bool
}
