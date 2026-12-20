import Foundation
import NextCupKit

/// Everything the guided timer needs for one run: the plan, the scaled numbers it
/// shows, and enough of the recipe to prefill the brew form at the end.
struct TimerSetup: Identifiable, Hashable {
  let id = UUID()
  let plan: TimerPlan
  let recipeID: UUID
  let recipeName: String
  let methodName: String?
  let tempC: Double?
  /// The recipe after scaling to the dose the user chose.
  let scaled: ScalableRecipe
  /// Each step's kind (StepKind raw value) by the step's `order`.
  var stepKinds: [String] = []
  /// The built-in method's key (or its style for one the user made), so the timer
  /// words each step the way that brewer is used.
  var methodKey: String?
  /// Chosen on the Start brew page and carried into the brew form.
  var repeatSourceID: UUID?
  var blend: [DraftBean] = []
  var beanID: UUID?
  var beanName: String?
  var grinderID: UUID?
  var grindSetting = ""

  /// The Start brew choices of the last run, so a timer reopened from the Live
  /// Activity or Siri, which is rebuilt from the recipe alone, still logs them.
  static let choicesKey = "nextcup.timer.choices"

  func rememberChoices(in defaults: UserDefaults = .standard) {
    defaults.set(
      [
        "repeatSource": repeatSourceID?.uuidString ?? "",
        "recipe": recipeID.uuidString, "dose": String(scaled.doseG),
        "blend": (try? JSONEncoder().encode(blend).base64EncodedString()) ?? "",
        "bean": beanID?.uuidString ?? "", "beanName": beanName ?? "",
        "grinder": grinderID?.uuidString ?? "", "grind": grindSetting,
      ], forKey: Self.choicesKey)
  }

  /// This setup with the last run's choices, only when the timer picks up that saved run
  /// (the match `TimerSession` makes): a fresh run from Siri or a link keeps none.
  func withRememberedChoices(
    resuming run: TimerSnapshot?, now: Date, from defaults: UserDefaults = .standard
  ) -> TimerSetup {
    guard let run, run.plan == plan, !TimerSession.isStale(run, now: now),
      let saved = defaults.dictionary(forKey: Self.choicesKey) as? [String: String],
      saved["recipe"] == recipeID.uuidString, saved["dose"] == String(scaled.doseG)
    else { return self }
    var setup = self
    setup.repeatSourceID = saved["repeatSource"].flatMap(UUID.init(uuidString:))
    if let text = saved["blend"], let data = Data(base64Encoded: text) {
      setup.blend = (try? JSONDecoder().decode([DraftBean].self, from: data)) ?? []
    }
    setup.beanID = saved["bean"].flatMap(UUID.init(uuidString:))
    setup.beanName = saved["beanName"].flatMap { $0.isEmpty ? nil : $0 }
    setup.grinderID = saved["grinder"].flatMap(UUID.init(uuidString:))
    setup.grindSetting = saved["grind"] ?? ""
    return setup
  }

  static func == (lhs: TimerSetup, rhs: TimerSetup) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  /// The brew form values for a finished run: recipe numbers, with the time the
  /// timer actually reached.
  func seed(elapsedS: Double, endedEarly: Bool) -> BrewFormSeed {
    BrewFormSeed(
      sessionKey: id.uuidString, recipeID: recipeID, recipeName: recipeName,
      methodName: methodName, doseG: scaled.doseG, waterG: scaled.waterG, tempC: tempC,
      totalTimeS: Int(elapsedS.rounded()), targetTimeS: plan.totalDurationS,
      endedEarly: endedEarly, repeatSourceID: repeatSourceID, blend: blend,
      beanID: beanID, beanName: beanName, grinderID: grinderID,
      grindSetting: grindSetting)
  }
}

enum TimerPlanBuilder {
  /// Seconds the brew runs after the last step when the recipe gives no total time.
  static let tailS = 30

  /// Builds the plan for a recipe at `doseG`. Water targets scale with the dose and
  /// pour-over times stretch gently; an AI tuning for the batch sets the temperature and
  /// stretches every step to its total time instead. A brew too big for the user's brewer
  /// or with a pour that cannot be poured is put right by `BrewEngine`, whatever started it.
  @MainActor static func setup(
    for recipe: Recipe, doseG: Double, tuning: BrewSizeAI.Tuning? = nil, fits: Bool = true
  ) throws -> TimerSetup {
    let scaled = try RecipeScaler.scale(recipe.scalable, toDose: doseG).recipe
    var draft = RecipeEditorService.draft(
      from: recipe, scaledTo: doseG, tuning: tuning, name: recipe.name)
    let planned = BrewEngine.plan(draft, methodKey: recipe.method?.builtInKey, fits: fits).draft
    // Made smaller: rebuilt from that dose, so reopening the timer at it gives this plan.
    if planned.doseG < draft.doseG {
      return try setup(for: recipe, doseG: planned.doseG, tuning: tuning, fits: false)
    }
    draft = planned
    let timerSteps = draft.steps.enumerated().map { index, step in
      TimerStep(
        order: index, label: RecipeFormat.title(step.kind), instruction: step.instruction,
        startOffsetS: step.startOffsetS, targetCumulativeWaterG: step.targetCumulativeWaterG)
    }
    let lastOffset = timerSteps.map(\.startOffsetS).max() ?? 0
    let declared = draft.totalTimeS ?? 0
    let total = declared > lastOffset ? declared : lastOffset + tailS
    let plan = try TimerPlan(steps: timerSteps, totalDurationS: total)
    return TimerSetup(
      plan: plan, recipeID: recipe.id, recipeName: recipe.name, methodName: recipe.method?.name,
      tempC: tuning?.tempC ?? recipe.tempC, scaled: scaled,
      stepKinds: draft.steps.map(\.kind.rawValue),
      methodKey: recipe.method?.builtInKey ?? recipe.method?.style.rawValue)
  }

  /// Gram amounts written in a step ("Pour to 500 g") follow the batch, like its target:
  /// every weight in a recipe scales with the dose.
  static func scaledWeights(in text: String, by factor: Double) -> String {
    guard abs(factor - 1) > 0.001 else { return text }
    return text.replacing(/(\d+(?:\.\d+)?)(\s?)g\b/) { match in
      let grams = (Double(match.output.1) ?? 0) * factor
      return "\(Int(grams.rounded()))\(match.output.2)g"
    }
  }
}

extension Recipe {
  /// Pour-over times stretch gently with the dose; steeps, espresso and cold brew keep theirs.
  /// A tuning's total time wins when the recipe has one to measure it against.
  func timingFactor(doseG: Double, tuning: BrewSizeAI.Tuning? = nil) -> Double {
    if let tuning, let total = totalTimeS, total > 0 {
      return Double(tuning.totalTimeS) / Double(total)
    }
    return RecipeTiming.factor(
      isPourOver: method?.style == .pourOver, recipeDoseG: self.doseG, doseG: doseG)
  }
}
