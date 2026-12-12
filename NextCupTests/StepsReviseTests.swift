import Foundation
import NextCupKit
import Testing

@testable import NextCup

@MainActor
@Suite("Edit with AI on Start brew")
struct StepsReviseTests {
  /// Steep then release: close, pour, stir, wait, open, drawdown.
  private func base() -> RecipeDraft {
    var draft = RecipeDraft()
    draft.name = "Steep then release"
    draft.doseG = 18
    draft.waterG = 270
    draft.tempC = 95
    draft.totalTimeS = 210
    draft.steps = [
      RecipeStepDraft(kind: .closeValve, startOffsetS: 0, instruction: "Close the valve."),
      RecipeStepDraft(
        kind: .pour, startOffsetS: 0, targetCumulativeWaterG: 270, instruction: "Pour it all."),
      RecipeStepDraft(kind: .stir, startOffsetS: 30, instruction: "Stir a few times."),
      RecipeStepDraft(kind: .wait, startOffsetS: 40, instruction: "Let it steep."),
      RecipeStepDraft(kind: .openValve, startOffsetS: 120, instruction: "Open the valve."),
      RecipeStepDraft(kind: .drawdown, startOffsetS: 125, instruction: "Let it drain."),
    ]
    return draft
  }

  @Test func theSameStepsShowNoChange() {
    let rows = StepsDiff.changes(from: base().steps, to: base().steps)
    #expect(rows.count == 6)
    #expect(rows.allSatisfy { $0.status == .same })
    #expect(StepsDiff.figures(from: base(), to: base(), units: UnitPreferences()).isEmpty)
  }

  @Test func aLongerSteepMarksOnlyTheStepsThatMoved() {
    var after = base()
    after.steps[4].startOffsetS = 150
    after.steps[5].startOffsetS = 155
    after.totalTimeS = 240
    let rows = StepsDiff.changes(from: base().steps, to: after.steps)
    #expect(rows.map(\.status) == [.same, .same, .same, .same, .changed, .changed])
    #expect(rows[4].timeChanged && !rows[4].waterChanged && !rows[4].textChanged)
    #expect(
      StepsDiff.figures(from: base(), to: after, units: UnitPreferences())
        == ["Total time 3:30 to 4:00"])
  }

  @Test func aStepPutInOrTakenOutDoesNotMarkTheRest() {
    var added = base()
    added.steps.insert(
      RecipeStepDraft(kind: .swirl, startOffsetS: 35, instruction: "Swirl once."), at: 3)
    let more = StepsDiff.changes(from: base().steps, to: added.steps)
    #expect(more.map(\.status) == [.same, .same, .same, .added, .same, .same, .same])

    var removed = base()
    removed.steps.remove(at: 2)
    let fewer = StepsDiff.changes(from: base().steps, to: removed.steps)
    #expect(fewer.map(\.status) == [.same, .same, .removed, .same, .same, .same])
    #expect(fewer[2].badge == "Removed")
  }

  @Test func aSplitPourShowsTheOldAmount() {
    var after = base()
    after.steps[1].targetCumulativeWaterG = 150
    let rows = StepsDiff.changes(from: base().steps, to: after.steps)
    #expect(rows[1].status == .changed && rows[1].waterChanged)
    #expect(rows[1].spoken(UnitPreferences()).contains("was 270 g"))
  }

  @Test func thePayloadSendsTheComplaintAndAsksForOnlyThatChange() {
    let payload = RecipeReviewAI.revisePayload(
      base(), methodName: "Switchable immersion dripper", critique: " the steep is too short ")
    #expect(payload.schemaName == "recipe_revise")
    #expect(payload.system.contains("Change only what the note asks for"))
    #expect(payload.userText.contains("Their note: the steep is too short"))
    #expect(payload.userText.contains("4. at 40 s, wait: Let it steep."))
    // The improve prompt rewrites freely; this one must not be it.
    let improve = RecipeReviewAI.payload(base(), methodName: nil, note: "x")
    #expect(payload.system != improve.system)
  }

  @Test func anAnswerThatOnlyLengthensTheSteepParsesToThatChange() throws {
    let draft = base()
    let review = try #require(
      RecipeReviewAI.parse(
        RecipeReviewAI.fakeRevision(of: draft), base: draft, source: "On this iPhone"))
    #expect(review.draft.doseG == 18 && review.draft.waterG == 270 && review.draft.tempC == 95)
    #expect(review.draft.totalTimeS == 240)
    #expect(review.draft.steps.map(\.startOffsetS) == [0, 0, 30, 40, 150, 155])
    #expect(review.draft.steps.map(\.instruction) == draft.steps.map(\.instruction))
    #expect(review.changes.first?.what == "Steep 1:20 to 1:50")
  }

  /// Steps get new ids each time a recipe is read, so the drafts differ but brew the same.
  @Test func theSameRecipeReadTwiceHasTheSameKey() {
    let first = base()
    let second = base()
    #expect(first != second)
    #expect(StepsDiff.key(first) == StepsDiff.key(second))
    var longer = base()
    longer.steps[4].startOffsetS = 150
    #expect(StepsDiff.key(first) != StepsDiff.key(longer))
  }

  @Test func aRewordedStepSaysItsNewWords() {
    var after = base()
    after.steps[3].instruction = "Let it steep for two minutes."
    let rows = StepsDiff.changes(from: base().steps, to: after.steps)
    #expect(rows[3].status == .changed && rows[3].textChanged)
    #expect(rows[3].spoken(UnitPreferences()).contains("now reads: Let it steep for two minutes."))
  }

  @Test func aRevisedCopyIsNamedOnce() {
    #expect(RecipeReviewAI.revisedName("Steep then release") == "Steep then release (AI edit)")
    #expect(
      RecipeReviewAI.revisedName("Steep then release (AI edit)")
        == "Steep then release (AI edit)")
  }
}
