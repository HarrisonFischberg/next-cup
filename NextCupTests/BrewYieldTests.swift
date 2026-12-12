import NextCupKit
import Testing

@testable import NextCup

@Suite("Brew amount")
struct BrewYieldTests {
  @Test func readsLikeTheWheelInEachUnit() {
    // 15 g : 250 g keeps 30 g in the grounds, so it makes 220 ml.
    #expect(BrewYield.ml.amountText(doseG: 15, waterG: 250) == "220 ml")
    #expect(BrewYield.oz.amountText(doseG: 15, waterG: 250) == "7 oz")
    #expect(BrewYield.cups.amountText(doseG: 15, waterG: 250) == "0.9 cups")
  }

  @Test func anAmountPickedOnTheWheelComesBack() {
    let ratio = 250.0 / 15
    let dose = 12 * BrewYield.oz.millilitres / (ratio - 2)
    #expect(BrewYield.oz.amountText(doseG: dose, waterG: dose * ratio) == "12 oz")
  }

  @Test func concentratedOutputIsAlreadyInTheCup() {
    #expect(BrewYield.ml.amountText(doseG: 18, waterG: 36) == "36 ml")
    #expect(BrewYield.ml.amountText(doseG: 18, waterG: 54) == "54 ml")
    #expect(BrewYield.ml.amountText(doseG: 18, waterG: 72) == "72 ml")
    #expect(BrewYield.ml.amountText(doseG: 18, waterG: 73) == "37 ml")
    #expect(BrewYield.ml.amountText(doseG: 0, waterG: 73) == nil)
  }

  @Test func wheelTracksManualScalingIceAndConcentrate() throws {
    let filter = ScalableRecipe(doseG: 15, waterG: 250)
    let double = try RecipeScaler.scale(filter, toDose: 30).recipe
    #expect(BrewYield.ml.nearestCup(for: filter) == 200)
    #expect(BrewYield.ml.nearestCup(for: double) == 450)
    #expect(BrewYield.ml.nearestCup(for: .init(doseG: 50, waterG: 150)) == 150)
    let iced = ScalableRecipe(doseG: 20, waterG: 240, iceG: 100, includesIce: true)
    #expect(BrewYield.ml.nearestCup(for: iced) == 300)
  }

  @Test func needsBothDoseAndWater() {
    #expect(BrewYield.oz.amountText(doseG: nil, waterG: 250) == nil)
    #expect(BrewYield.oz.amountText(doseG: 15, waterG: nil) == nil)
  }
}
