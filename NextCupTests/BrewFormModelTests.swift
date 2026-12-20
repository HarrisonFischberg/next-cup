import CoreGraphics
import Foundation
import ImageIO
import NextCupKit
import SwiftData
import Testing
import UniformTypeIdentifiers

@testable import NextCup

@MainActor
@Suite("BrewFormModel")
struct BrewFormModelTests {
  /// Holds the container so the context stays valid for the whole test.
  @MainActor
  private struct Harness {
    let container: ModelContainer
    let store: Store
    let draftStore: DraftStore
    let defaults: UserDefaults

    init() throws {
      container = try NextCupContainer.make(inMemory: true)
      store = Store(context: container.mainContext)
      draftStore = DraftStore(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("nextcup-form-\(UUID().uuidString)/brew-draft.json"))
      defaults = UserDefaults(suiteName: "nextcup.formtests.\(UUID().uuidString)") ?? .standard
    }

    func model(
      seed: BrewFormSeed? = nil, editing: Brew? = nil, repeating: Brew? = nil,
      resuming: Bool = false, failSave: Bool = false
    ) -> BrewFormModel {
      BrewFormModel(
        seed: seed, editing: editing, repeating: repeating, store: store,
        draftStore: draftStore, resuming: resuming, defaults: defaults,
        simulatesSaveFailure: failSave)
    }

    func brews() throws -> [Brew] { try container.mainContext.fetch(FetchDescriptor<Brew>()) }
  }

  private func seed(key: String = "run-1") -> BrewFormSeed {
    BrewFormSeed(
      sessionKey: key, recipeID: UUID(), recipeName: "Test cone", methodName: "Cone",
      doseG: 15, waterG: 250, tempC: 94, totalTimeS: 187, targetTimeS: 180, endedEarly: false)
  }

  private func jpegWithGPS() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 37.33, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 122.03, kCGImagePropertyGPSLongitudeRef: "W",
      ],
      kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "home kitchen"],
    ]
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()), properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func metadata(of data: Data) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
  }

  // MARK: Brew again

  @Test func repeatShowsOnlyChangedSettingsAndComparesTheExactSource() throws {
    let harness = try Harness()
    let source = try beanBrew(harness).brew
    source.ratingTenths = 82
    let model = harness.model(repeating: source)
    model.draft.grindSetting = "20 clicks"
    model.draft.totalTimeS = 172
    model.draft.tempC = 95
    model.draft.verdict = Verdict.balanced.rawValue
    model.draft.ratingTenths = 91
    #expect(model.save())
    let cup = try #require(try harness.store.find(Brew.self, id: model.draft.id))
    let result = try #require(BrewComparison(brew: cup, store: harness.store))
    #expect(result.headline == "Rated 0.9 higher")
    #expect(result.changes.map { $0.id } == ["Grind", "Temperature"])
    #expect(result.outcomes.last?.before == "Sour")
    #expect(result.outcomes.last?.after == "Balanced")
    source.ratingTenths = nil
    #expect(BrewComparison(brew: cup, store: harness.store)?.headline == "How it changed")
    cup.repeatSourceID = UUID()
    #expect(BrewComparison(brew: cup, store: harness.store) == nil)
  }

  @Test func timerRepeatRetainsItsSourceAcrossDraftRestoration() throws {
    let harness = try Harness()
    let source = try beanBrew(harness).brew
    var run = seed()
    run.repeatSourceID = BrewAgainStart(source).repeatSourceID
    let model = harness.model(seed: run)
    model.flushDraft(force: true)
    let restored = harness.model(resuming: true)
    #expect(restored.save())
    let cup = try #require(try harness.store.find(Brew.self, id: restored.draft.id))
    #expect(cup.repeatSourceID == source.id)
    #expect(BrewComparison(brew: cup, store: harness.store) == nil)
  }

  /// A saved brew with a bean, a verdict, notes and a measured time.
  private func beanBrew(_ harness: Harness) throws -> (brew: Brew, bean: Bean) {
    let method = BrewMethod(name: "Cone", style: .pourOver)
    let bean = Bean(name: "Synthetic Natural")
    let brew = Brew(date: Date(timeIntervalSince1970: 1_000))
    brew.method = method
    brew.doseG = 18
    brew.waterG = 288
    brew.tempC = 93
    brew.totalTimeS = 172
    brew.grindSetting = "21 clicks"
    brew.verdict = .sour
    brew.ratingTenths = 6
    brew.notes = "Thin and sharp."
    harness.container.mainContext.insert(method)
    harness.container.mainContext.insert(bean)
    harness.container.mainContext.insert(brew)
    let use = BrewBean(grams: 18, beanNameSnapshot: bean.name)
    harness.container.mainContext.insert(use)
    use.bean = bean
    brew.beans = [use]
    if case .failure(let error) = harness.store.save() { throw error }
    return (brew, bean)
  }

  @Test func shortcutUsesFrequentRecentPairForSelectedMethod() throws {
    let harness = try Harness()
    let (source, _) = try beanBrew(harness)
    let method = try #require(source.method)
    let espresso = BrewMethod(name: "Espresso", style: .espresso)
    let context = harness.container.mainContext
    context.insert(espresso)
    let model = harness.model()
    model.refreshShortcut(for: espresso)
    #expect(model.shortcut == .init(dose: 18, water: 36))
    for (index, dose) in [18.0, 16, 16, 21].enumerated() {
      let brew = Brew(date: source.date.addingTimeInterval(Double(index + 1)))
      context.insert(brew)
      brew.method = method
      brew.doseG = dose
      brew.waterG = dose * 16
      try context.save()
      model.refreshShortcut(for: method)
      let expected = index < 2 ? 18.0 : 16
      #expect(model.shortcut == .init(dose: expected, water: expected * 16))
    }
    model.refreshShortcut(for: nil)
    #expect(model.shortcut == .init(dose: 15, water: 250))
  }

  @Test func brewAgainOpensWithTheSameBeanMethodAndAmountsButNoTiming() throws {
    let harness = try Harness()
    let (source, bean) = try beanBrew(harness)
    let model = harness.model(repeating: source)

    #expect(model.draft.id != source.id)
    #expect(model.draft.methodID == source.method?.id)
    #expect(model.draft.doseG == 18)
    #expect(model.draft.waterG == 288)
    #expect(model.draft.tempC == 93)
    #expect(model.draft.grindSetting == "21 clicks")
    #expect(model.draft.beans?.first?.beanID == bean.id)
    #expect(model.draft.totalTimeS == nil)
    #expect(model.draft.verdict == nil)
    #expect(model.draft.notes.isEmpty)
    #expect(model.draft.date > source.date)
  }

  @Test func savingARepeatMakesASecondBrewWithTheBeanAndLeavesTheFirstAlone() throws {
    let harness = try Harness()
    let (source, bean) = try beanBrew(harness)
    let model = harness.model(repeating: source)
    #expect(model.save())

    let all = try harness.brews()
    #expect(all.count == 2)
    let repeated = try #require(all.first { $0.id != source.id })
    #expect(repeated.repeatSourceID == source.id)
    #expect(repeated.beans?.count == 1)
    #expect(repeated.beans?.first?.bean?.id == bean.id)
    #expect(repeated.beans?.first?.grams == 18)
    #expect(repeated.totalTimeS == nil)
    #expect(source.totalTimeS == 172)
    #expect(source.notes == "Thin and sharp.")
    #expect(source.beans?.count == 1)
  }

  @Test func aRepeatKeepsItsOwnDraftAndLeavesTheNewBrewDraftAlone() throws {
    let harness = try Harness()
    let (source, _) = try beanBrew(harness)
    let blank = harness.model()
    blank.draft.notes = "half typed"
    blank.flushDraft()

    let file = DraftStore.repeating(source.id)
    let repeated = BrewFormModel(
      seed: nil, repeating: source, store: harness.store, draftStore: file,
      defaults: harness.defaults)
    repeated.draft.grindSetting = "23 clicks"
    repeated.flushDraft()
    defer { _ = file.clear() }

    let reopened = BrewFormModel(
      seed: nil, repeating: source, store: harness.store, draftStore: file, resuming: true,
      defaults: harness.defaults)
    #expect(reopened.draft.grindSetting == "23 clicks")
    #expect(reopened.draft.id == repeated.draft.id)
    #expect(reopened.draft.repeatSourceID == source.id)
    #expect(harness.model(resuming: true).draft.notes == "half typed")
  }

  @Test func editingASavedBrewStillLeavesItsBeansAlone() throws {
    let harness = try Harness()
    let (source, bean) = try beanBrew(harness)
    let model = harness.model(editing: source)
    model.draft.notes = "Better with a finer grind."
    #expect(model.save())
    #expect(try harness.brews().count == 1)
    #expect(source.beans?.first?.bean?.id == bean.id)
    #expect(source.notes == "Better with a finer grind.")
  }

  @Test func cancellingAnEditPutsTheSavedValuesBackAndLeavesNoDraft() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    let model = harness.model(editing: brew)
    let saved = model.draft
    model.draft.grindSetting = "40"
    model.draft.notes = "slipped"
    model.flushDraft()
    model.revert()
    #expect(model.draft == saved)
    #expect(harness.draftStore.load() == .none)
    #expect(brew.notes != "slipped")
  }

  // MARK: Autosave and restore

  @Test func flushedDraftReopensFromTheJournalWithoutANotice() throws {
    let harness = try Harness()
    let first = harness.model()
    first.draft.doseG = 16
    first.draft.grindSetting = "21 clicks"
    first.draft.notes = "Sweet, a bit short."
    first.flushDraft()

    let reopened = harness.model(resuming: true)
    #expect(reopened.draft == first.draft)
    #expect(reopened.notice == nil)
  }

  @Test func aNewOpeningStartsCleanAndLeavesTheUnsavedBrewAlone() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    let first = harness.model(editing: brew)
    first.draft.notes = "unsaved edit"
    first.flushDraft()

    let again = BrewFormModel(
      seed: nil, editing: brew, store: harness.store,
      draftStore: DraftStore(
        fileURL: harness.draftStore.fileURL.deletingLastPathComponent()
          .appendingPathComponent("brew-edit-again.json")), defaults: harness.defaults)
    #expect(again.draft.notes == brew.notes)
    #expect(again.notice == nil)
    again.flushDraft()
    guard case .draft(let kept) = harness.draftStore.load() else {
      Issue.record("the unsaved edit was removed by another opening")
      return
    }
    #expect(kept.notes == "unsaved edit")
  }

  @Test func leavingAnUntouchedFormLeavesNoDraftAndNoNotice() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    harness.model().flushDraft()
    #expect(harness.draftStore.load() == .none)
    #expect(harness.model().notice == nil)

    harness.model(editing: brew).flushDraft()
    #expect(harness.draftStore.load() == .none)
    #expect(harness.model(editing: brew).notice == nil)
  }

  @Test func seededFormRestoresItsOwnDraftButNotAnotherRuns() throws {
    let harness = try Harness()
    let first = harness.model(seed: seed(key: "run-1"))
    first.draft.notes = "typed after the timer"
    first.flushDraft()

    #expect(harness.model(seed: seed(key: "run-1")).draft.notes == "typed after the timer")
    let other = harness.model(seed: seed(key: "run-2"))
    #expect(other.draft.notes.isEmpty)
    #expect(other.draft.totalTimeS == 187)
  }

  @Test func seedFillsActualValuesAndKeepsTargetsSeparate() throws {
    let harness = try Harness()
    let model = harness.model(seed: seed())
    #expect(model.draft.doseG == 15)
    #expect(model.draft.totalTimeS == 187)
    #expect(model.draft.targets?.totalTimeS == 180)
    model.draft.totalTimeS = 200
    #expect(model.draft.targets?.totalTimeS == 180)
  }

  @Test func seedWithoutAGrinderLogsTheOneUsedLast() throws {
    let harness = try Harness()
    let grinder = Grinder(name: "Hand mill")
    harness.container.mainContext.insert(grinder)
    harness.defaults.set(grinder.id.uuidString, forKey: BrewFormModel.lastGrinderKey)
    #expect(harness.model(seed: seed()).draft.grinderID == grinder.id)
    var chosen = seed(key: "run-2")
    chosen.grinderID = UUID()
    #expect(harness.model(seed: chosen).draft.grinderID == chosen.grinderID)
  }

  @Test func corruptDraftIsDiscardedWithANotice() throws {
    let harness = try Harness()
    try FileManager.default.createDirectory(
      at: harness.draftStore.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("garbage".utf8).write(to: harness.draftStore.fileURL)
    let model = harness.model(resuming: true)
    #expect(model.draft.doseG == nil)
    #expect(model.notice?.message.contains("discarded") == true)
  }

  @Test func failedAutosaveIsShownAndTheDraftStaysInMemory() throws {
    let harness = try Harness()
    struct Boom: Error {}
    let model = BrewFormModel(
      seed: nil, store: harness.store,
      draftStore: DraftStore(fileURL: harness.draftStore.fileURL) { _, _ in throw Boom() },
      defaults: harness.defaults)
    model.draft.notes = "still here"
    model.flushDraft()
    #expect(model.notice?.kind == .error)
    #expect(model.draft.notes == "still here")
  }

  // MARK: Honest saves

  @Test func saveWritesTheBrewAndClearsTheDraftAfterTheWrite() throws {
    let harness = try Harness()
    let model = harness.model(seed: seed())
    model.draft.grindSetting = " 21 clicks "
    model.draft.verdict = Verdict.sour.rawValue
    model.draft.ratingTenths = 7
    #expect(harness.draftStore.load() != .none)

    #expect(model.save())
    let brews = try harness.brews()
    #expect(brews.count == 1)
    #expect(brews[0].doseG == 15)
    #expect(brews[0].totalTimeS == 187)
    #expect(brews[0].grindSetting == "21 clicks")
    #expect(brews[0].verdict == .sour)
    #expect(brews[0].ratingTenths == 7)
    #expect(brews[0].targetsJSON != nil)
    #expect(harness.draftStore.load() == .none)
    #expect(model.savedBrewID == brews[0].id)
  }

  @Test func savingTwiceDoesNotCreateASecondBrew() throws {
    let harness = try Harness()
    let model = harness.model(seed: seed())
    #expect(model.save())
    #expect(!model.save())
    #expect(try harness.brews().count == 1)
  }

  @Test func simulatedWriteFailureShowsAnErrorAndKeepsTheDraft() throws {
    let harness = try Harness()
    let model = harness.model(seed: seed(), failSave: true)
    model.draft.notes = "do not lose me"
    #expect(!model.save())
    #expect(model.saveError?.contains("Not saved") == true)
    #expect(model.savedBrewID == nil)
    #expect(try harness.brews().isEmpty)
    guard case .draft(let kept) = harness.draftStore.load() else {
      Issue.record("draft was not kept after a failed save")
      return
    }
    #expect(kept.notes == "do not lose me")
    #expect(model.draft.notes == "do not lose me")
    #expect(model.canSave)
  }

  @Test func saveNeedsDoseAndWater() throws {
    let harness = try Harness()
    let model = harness.model()
    #expect(!model.canSave)
    #expect(!model.save())
    model.draft.doseG = 15
    model.draft.waterG = 250
    #expect(model.canSave)
    #expect(model.ratioLabel == "1:16.7")
  }

  @Test func lastUsedMethodIsRememberedForTheNextBlankForm() throws {
    let harness = try Harness()
    let first = BrewMethod(name: "First", style: .pourOver)
    first.sortOrder = 0
    let second = BrewMethod(name: "Second", style: .immersion)
    second.sortOrder = 1
    harness.container.mainContext.insert(first)
    harness.container.mainContext.insert(second)

    let model = harness.model()
    #expect(model.draft.methodID == first.id)
    model.draft.methodID = second.id
    model.draft.doseG = 15
    model.draft.waterG = 250
    #expect(model.save())
    #expect(harness.model().draft.methodID == second.id)
  }

  // MARK: Editing a saved brew

  private func savedBrew(_ harness: Harness) throws -> Brew {
    let first = harness.model()
    first.draft.doseG = 15
    first.draft.waterG = 250
    first.draft.grindSetting = "21 clicks"
    first.draft.verdict = Verdict.sour.rawValue
    first.draft.ratingTenths = 7
    first.draft.notes = "Sweet, a bit short."
    #expect(first.save())
    return try #require(try harness.brews().first)
  }

  @Test func editOpensWithTheSavedValuesAndSavesOverTheSameBrew() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    let model = harness.model(editing: brew)
    #expect(model.isEditing)
    #expect(model.draft.id == brew.id)
    #expect(model.draft.doseG == 15)
    #expect(model.draft.grindSetting == "21 clicks")
    #expect(model.draft.verdict == Verdict.sour.rawValue)
    #expect(model.draft.ratingTenths == 7)
    #expect(model.notice == nil)

    model.draft.doseG = 16
    model.draft.notes = "Sweeter at 16 g."
    #expect(model.save())
    let brews = try harness.brews()
    #expect(brews.count == 1, "an edit never makes a second brew")
    #expect(brews[0].doseG == 16)
    #expect(brews[0].notes == "Sweeter at 16 g.")
    #expect(brews[0].grindSetting == "21 clicks")
  }

  @Test func editDraftResumesForTheSameBrewOnly() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    let first = harness.model(editing: brew)
    first.draft.notes = "unsaved edit"
    first.flushDraft()

    #expect(harness.model(editing: brew, resuming: true).draft.notes == "unsaved edit")
    let other = Brew()
    harness.container.mainContext.insert(other)
    #expect(harness.model(editing: other, resuming: true).draft.id == other.id)
    #expect(harness.model(editing: other, resuming: true).draft.notes.isEmpty)
  }

  @Test func failedEditSaveKeepsTheSavedBrewAndTheEditedDraft() throws {
    let harness = try Harness()
    let brew = try savedBrew(harness)
    let model = harness.model(editing: brew, failSave: true)
    model.draft.doseG = 18
    #expect(!model.save())
    #expect(model.saveError != nil)
    #expect(try harness.brews().first?.doseG == 15)
    #expect(model.draft.doseG == 18)
  }

  // MARK: Stepping in the user's units

  @Test func stepsChangeWhatIsShownInOunces() throws {
    let harness = try Harness()
    let model = harness.model()
    let ounces = UnitPreferences(weight: .ounces)
    model.draft.doseG = 15
    model.stepWeight(
      \.doseG, direction: 1, units: ounces, gramStep: 0.1, ounceStep: 0.01, start: 15)
    let shown = ounces.displayWeight(grams: try #require(model.draft.doseG))
    #expect(abs(shown - 0.54) < 0.0001, "0.53 oz plus one 0.01 oz step, got \(shown)")
  }

  @Test func firstTapStartsFromTheDefault() throws {
    let harness = try Harness()
    let model = harness.model()
    model.stepWeight(
      \.waterG, direction: -1, units: UnitPreferences(), gramStep: 1, ounceStep: 0.05,
      start: BrewFormModel.defaultWaterG)
    #expect(model.draft.waterG == 250)
    model.stepTime(direction: 1)
    #expect(model.draft.totalTimeS == 180)
    model.stepTime(direction: 1)
    #expect(model.draft.totalTimeS == 185)
  }

  // MARK: Photo privacy

  @Test func attachedPhotoHasNoLocationAndIsWhatGetsStored() async throws {
    let harness = try Harness()
    let original = try jpegWithGPS()
    #expect(try metadata(of: original)[kCGImagePropertyGPSDictionary] != nil)

    let model = harness.model()
    model.draft.doseG = 15
    model.draft.waterG = 250
    await model.attachPhoto(original)
    #expect(model.photoError == nil)
    #expect(model.save())

    let stored = try #require(try harness.brews().first?.photo)
    let properties = try metadata(of: stored)
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    #expect(exif[kCGImagePropertyExifUserComment] == nil)
    #expect(!String(decoding: stored, as: UTF8.self).contains("home kitchen"))
  }

  @Test func aFileThatIsNotAPhotoAttachesNothing() async throws {
    let harness = try Harness()
    let model = harness.model()
    await model.attachPhoto(Data("not an image".utf8))
    #expect(model.draft.photo == nil)
    #expect(model.photoError != nil)
  }
}
