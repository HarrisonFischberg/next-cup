import Foundation
import NextCupKit
import Security
import SwiftData
import Testing
import UIKit

@testable import NextCup

/// A journal as an early build wrote it: the same entity name and schema version, fewer
/// fields. The app never bumped its schema version while adding fields, so every update
/// relies on a store like this still opening.
private enum EarlySchema: VersionedSchema {
  static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
  static var models: [any PersistentModel.Type] { [Brew.self] }

  @Model final class Brew {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var date: Date = Date()
    var doseG: Double?
    var notes: String = ""

    init(notes: String) { self.notes = notes }
  }
}

extension DataArchive {
  fileprivate func with(exportedAt: Date) -> DataArchive {
    var copy = self
    copy.exportedAt = exportedAt
    return copy
  }
}

@Suite(.serialized) @MainActor struct UnderTheHoodTests {
  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("hood-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: The journal people already have

  /// `Fixtures/journal-1.7.store` is a journal written with the data model version 1.7
  /// shipped with. It is never regenerated: a change to a model that stops this store
  /// opening, or loses what is in it, would do the same to every journal in the field, and
  /// needs a new schema version with a migration stage before it ships.
  @Test func theJournalVersion1_7WroteStillOpensWithEverythingInIt() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/journal-1.7.store")
    let url = try folder().appendingPathComponent("journal.store")
    try FileManager.default.copyItem(at: fixture, to: url)
    let container = try NextCupContainer.make(url: url)
    let context = container.mainContext

    let brews = try context.fetch(FetchDescriptor<Brew>(sortBy: [SortDescriptor(\.date)]))
    #expect(brews.map(\.notes) == ["Fixture brew 0", "Fixture brew 1", "Fixture brew 2"])
    #expect(brews.map(\.ratingTenths) == [30, 35, 40])
    #expect(brews.map(\.isFavorite) == [false, false, true])
    #expect(brews.allSatisfy { $0.doseG == 15 && $0.waterG == 250 && $0.verdict == .balanced })
    #expect(brews.allSatisfy { $0.method?.name == "Fixture V60" })
    #expect(brews.allSatisfy { $0.recipe?.name == "Fixture 15 to 250" })
    #expect(brews.allSatisfy { $0.grinder?.name == "Fixture Grinder" })
    #expect(brews.allSatisfy { $0.waterProfile?.name == "Fixture Water" })
    #expect(brews.allSatisfy { $0.beans?.first?.bean?.name == "Fixture Gesha" })
    #expect(brews[0].suggestionsMade?.first?.toValue == "18")
    #expect(brews[0].aiRequests?.first?.modelID == "fixture-model")

    let bean = try #require(try context.fetch(FetchDescriptor<Bean>()).first)
    #expect(bean.roaster?.city == "Portland")
    #expect(bean.bagFlavorNotes == ["jasmine", "peach"])
    #expect(bean.roastLevel == .light && bean.ratingTenths == 45)
    #expect(bean.photo == Data([1, 2, 3, 4]))
    #expect(bean.brewUses?.count == 3)

    let recipe = try #require(try context.fetch(FetchDescriptor<Recipe>()).first)
    #expect(recipe.isFavorite && recipe.doseG == 15 && recipe.waterG == 250)
    #expect(recipe.steps?.first?.targetCumulativeWaterG == 50)
    #expect(try context.fetch(FetchDescriptor<TaxonomyAlias>()).first?.rawValue == "panama")

    context.insert(Brew())
    try context.save()
    #expect(try context.fetchCount(FetchDescriptor<Brew>()) == 4)
  }

  // MARK: Lookups

  @Test func findReturnsTheOneBrewAmongManySavedOrNot() throws {
    let container = try NextCupContainer.make(inMemory: true)
    let store = Store(context: container.mainContext)
    let saved = (0..<50).map { _ in Brew() }
    saved.forEach(container.mainContext.insert)
    try container.mainContext.save()
    let unsaved = Brew()
    container.mainContext.insert(unsaved)

    #expect(try store.find(Brew.self, id: saved[17].id) === saved[17])
    #expect(try store.find(Brew.self, id: unsaved.id) === unsaved)
    #expect(try store.find(Brew.self, id: UUID()) == nil)
  }

  @Test func findReturnsTheOneSuggestion() throws {
    let container = try NextCupContainer.make(inMemory: true)
    let store = Store(context: container.mainContext)
    let all = (0..<10).map { _ in Suggestion() }
    all.forEach(container.mainContext.insert)
    try container.mainContext.save()
    #expect(try store.find(Suggestion.self, id: all[3].id) === all[3])
    #expect(try store.find(Suggestion.self, id: UUID()) == nil)
  }

  /// `upsert` is generic, so it must reach each model's own lookup and never add a second row.
  @Test func upsertThroughTheGenericPathKeepsOneRowPerID() throws {
    let container = try NextCupContainer.make(inMemory: true)
    let store = Store(context: container.mainContext)
    let id = UUID()
    for note in ["first", "second"] {
      try store.upsert(Brew.self, id: id, make: { Brew(id: id) }, update: { $0.notes = note })
      try container.mainContext.save()
    }
    let brews = try container.mainContext.fetch(FetchDescriptor<Brew>())
    #expect(brews.map(\.notes) == ["second"])

    let grinder = UUID()
    for name in ["Encore", "Ode"] {
      try store.upsert(
        Grinder.self, id: grinder, make: { Grinder(name: name) }, update: { $0.name = name })
    }
    #expect(try container.mainContext.fetch(FetchDescriptor<Grinder>()).map(\.name) == ["Ode"])
  }

  // MARK: Daily backup

  @Test func dailyBackupHoldsEverySavedRowAndRunsOncePerDay() async throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let container = try NextCupContainer.make(url: directory.appendingPathComponent("j.store"))
    let bean = Bean(name: "Geometry")
    bean.photo = Data([1, 2, 3])
    container.mainContext.insert(bean)
    let brew = Brew()
    brew.notes = "juicy"
    brew.beans = [BrewBean(grams: 15, beanNameSnapshot: "Geometry")]
    container.mainContext.insert(brew)
    try container.mainContext.save()
    let defaults = try #require(UserDefaults(suiteName: "hood.\(UUID().uuidString)"))
    defaults.set("old failure", forKey: BackupStatus.errorKey)
    let backups = BackupStore(directory: directory.appendingPathComponent("Backups"))

    await BackupStatus.runDaily(container, defaults: defaults, backups: backups)?.value

    let file = try #require(backups.list().first)
    let archive = try BackupStore.archive(at: file.url)
    #expect(archive.brews.map(\.notes) == ["juicy"])
    #expect(archive.brewBeans.count == 1)
    #expect(archive.beans.first?.photo == Data([1, 2, 3]))
    #expect(defaults.string(forKey: BackupStatus.errorKey) == nil)
    #expect(BackupStatus.runDaily(container, defaults: defaults, backups: backups) == nil)
  }

  /// Seven daily backups of a journal with photos hold each photo once, restore it, and
  /// drop it once no kept backup names it.
  @Test func backupsKeepEachPhotoOnceAndRestoreIt() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let container = try NextCupContainer.make(inMemory: true)
    let bag = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0) })
    let cup = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let bean = Bean(name: "Geometry")
    bean.photo = bag
    container.mainContext.insert(bean)
    let brew = Brew()
    brew.photo = cup
    container.mainContext.insert(brew)
    try container.mainContext.save()
    let backups = BackupStore(directory: directory)
    let photos = directory.appendingPathComponent("Photos")
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    func day(_ offset: Int) -> Date { start.addingTimeInterval(Double(offset) * 86_400) }
    func archive() throws -> DataArchive {
      try DataExporter.archive(in: container.mainContext)
    }

    for offset in 0..<3 { #expect(try backups.backUp(archive(), now: day(offset)) != nil) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path).count == 2)
    let newest = try #require(backups.list().first)
    // The backup file itself carries no photo: it stays small however many photos there are.
    #expect(try Data(contentsOf: newest.url).count < 20_000)
    let restored = try BackupStore.archive(at: newest.url)
    #expect(restored.beans.first?.photo == bag)
    #expect(restored.brews.first?.photo == cup)
    #expect(restored == (try archive()).with(exportedAt: restored.exportedAt))

    // The brew's photo is removed; once every backup that named it has rotated out, so has it.
    brew.photo = nil
    try container.mainContext.save()
    for offset in 3..<10 { try backups.backUp(archive(), now: day(offset)) }
    #expect(backups.list().count == 7)
    #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path).count == 1)
    #expect(try BackupStore.archive(at: backups.list()[0].url).beans.first?.photo == bag)
  }

  /// An older backup carries its photos inside the file; it still restores.
  @Test func aBackupFromBeforeStillRestoresItsPhotos() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let container = try NextCupContainer.make(inMemory: true)
    let bean = Bean(name: "Geometry")
    bean.photo = Data([9, 8, 7])
    container.mainContext.insert(bean)
    try container.mainContext.save()
    let backups = BackupStore(directory: directory)
    let archive = try DataExporter.archive(in: container.mainContext)
    let url = try #require(try backups.backUp { try DataExporter.encode(archive) })
    #expect(try BackupStore.archive(at: url).beans.first?.photo == Data([9, 8, 7]))
  }

  // MARK: AI key

  /// The Keychain cannot be read while the iPhone is locked. A key read earlier in the run
  /// still answers, and changing or removing the key is seen at once.
  @Test func aKeyReadOnceStillAnswersWhenTheKeychainCannot() throws {
    let service = "test.nextcup.\(UUID().uuidString)"
    let keychain = KeychainStore(service: service)
    defer { try? keychain.removeKey(for: .anthropic) }
    try keychain.setKey("sk-one", for: .anthropic)
    #expect(try keychain.key(for: .anthropic) == "sk-one")
    // Stands in for the lock: the item is gone from the Keychain behind the store's back.
    SecItemDelete(
      [
        kSecClass: kSecClassGenericPassword, kSecAttrService: service,
        kSecAttrAccount: AIProvider.anthropic.rawValue,
      ] as CFDictionary)
    #expect(try KeychainStore(service: service).key(for: .anthropic) == "sk-one")
    #expect(KeychainStore(service: service).hasKey(for: .anthropic))

    try keychain.setKey("sk-two", for: .anthropic)
    #expect(try keychain.key(for: .anthropic) == "sk-two")
    try keychain.removeKey(for: .anthropic)
    #expect(try keychain.key(for: .anthropic) == nil)
    try keychain.setKey("sk-three", for: .anthropic)
    KeychainStore.forgetAll()
    #expect(try keychain.key(for: .anthropic) == "sk-three")
  }

  // MARK: Photos

  @Test func aPhotoIsDecodedOnceAndABadFileIsNotAPhoto() throws {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
    let square = renderer.image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
    let jpeg = try #require(square.jpegData(compressionQuality: 0.8))
    let first = try #require(DecodedPhoto.image(jpeg))
    #expect(DecodedPhoto.image(Data(jpeg)) === first)
    #expect(first.size == UIImage(data: jpeg)?.size)
    #expect(DecodedPhoto.image(Data([1, 2, 3])) == nil)
  }

  // MARK: Updating from an older build

  @Test func aJournalFromAnEarlierBuildStillOpensWithItsBrews() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("journal.store")
    do {
      let schema = Schema(versionedSchema: EarlySchema.self)
      let early = try ModelContainer(
        for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
      early.mainContext.insert(EarlySchema.Brew(notes: "from 1.0"))
      try early.mainContext.save()
    }

    let container = try NextCupContainer.make(url: url)
    let brews = try container.mainContext.fetch(FetchDescriptor<Brew>())
    #expect(brews.map(\.notes) == ["from 1.0"])
    #expect(brews.first?.isFavorite == false)
    #expect(try Store(context: container.mainContext).find(Brew.self, id: brews[0].id) != nil)
  }
}
