import Foundation
import NextCupKit
import SwiftData
import Testing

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

@Suite(.serialized) @MainActor struct UnderTheHoodTests {
  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("hood-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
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
    let archive = try DataImporter.decode(Data(contentsOf: file.url))
    #expect(archive.brews.map(\.notes) == ["juicy"])
    #expect(archive.brewBeans.count == 1)
    #expect(archive.beans.first?.photo == Data([1, 2, 3]))
    #expect(defaults.string(forKey: BackupStatus.errorKey) == nil)
    #expect(BackupStatus.runDaily(container, defaults: defaults, backups: backups) == nil)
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
