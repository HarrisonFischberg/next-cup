import Foundation
import NextCupKit
import SwiftData
import Testing

@testable import NextCup

@MainActor
@Suite("JournalFilter")
struct JournalFilterTests {
  @MainActor
  private struct Harness {
    let container: ModelContainer
    let pour: BrewMethod
    let press: BrewMethod
    let brews: [Brew]

    init() throws {
      container = try NextCupContainer.make(inMemory: true)
      let context = container.mainContext
      pour = BrewMethod(name: "Cone", style: .pourOver)
      press = BrewMethod(name: "Press", style: .immersion)
      context.insert(pour)
      context.insert(press)

      func brew(
        _ daysAgo: Int, method: BrewMethod, notes: String = "", grade: Int? = nil,
        bean: String? = nil
      ) -> Brew {
        let brew = Brew(date: Date(timeIntervalSince1970: 1_800_000_000 - Double(daysAgo) * 86_400))
        brew.method = method
        brew.notes = notes
        brew.ratingTenths = grade
        context.insert(brew)
        if let bean {
          let use = BrewBean(grams: 15, beanNameSnapshot: bean)
          context.insert(use)
          use.brew = brew
        }
        return brew
      }
      brews = [
        brew(1, method: pour, notes: "Sweet and clean", grade: 8, bean: "Ethiopia Guji"),
        brew(2, method: press, notes: "Heavy body", grade: 6, bean: "Colombia Huila"),
        brew(3, method: pour, notes: "Sour, grind finer", grade: 4, bean: "Ethiopia Guji"),
        brew(4, method: pour),
      ]
    }
  }

  @Test("pending cups survive another log and older dates, without duplicating today")
  func pendingTastings() throws {
    let h = try Harness()
    let logged = h.brews
    logged[1].verdict = .balanced
    let pending = JournalFilter.pendingTastings(in: logged, featuredID: logged[0].id)
    #expect(pending.map(\.id) == [logged[2].id, logged[3].id])
    logged[2].verdict = .sour
    let later = JournalFilter.pendingTastings(in: logged, featuredID: nil)
    #expect(later.map(\.id) == [logged[0].id, logged[3].id])
  }

  @Test("favorites and grinder identity intersect with existing filters")
  func favoritesAndGrinder() throws {
    let h = try Harness()
    let grinder = Grinder(name: "Hand mill")
    let other = Grinder(name: "Hand mill")
    h.container.mainContext.insert(grinder)
    h.container.mainContext.insert(other)
    h.brews[0].grinder = grinder
    h.brews[1].grinder = grinder
    h.brews[2].grinder = other
    h.brews[0].isFavorite = true
    h.brews[2].isFavorite = true
    var filter = JournalFilter(grinderID: grinder.id)
    #expect(filter.apply(to: h.brews).count == 2)
    filter.favoritesOnly = true
    #expect(filter.isNarrowing && filter.activeCount == 2)
    #expect(filter.apply(to: h.brews).map(\.id) == [h.brews[0].id])
    #expect(filter.apply(to: h.brews, alreadyNewestFirst: true).map(\.id) == [h.brews[0].id])
    filter.methodID = h.press.id
    #expect(filter.apply(to: h.brews).isEmpty)
    #expect(JournalFilter(favoritesOnly: true).apply(to: h.brews).count == 2)
  }

  @Test("no filter keeps everything, newest first")
  func defaultOrder() throws {
    let h = try Harness()
    let result = JournalFilter().apply(to: h.brews.reversed())
    #expect(result.map(\.date) == result.map(\.date).sorted(by: >))
    #expect(result.count == 4)
    #expect(!JournalFilter().isNarrowing)
  }

  @Test("reusing query order preserves all filters and sort choices")
  func queryOrder() throws {
    let h = try Harness()
    for sort in JournalSort.allCases {
      for search in ["", "  ", "guji", "sweet", "missing"] {
        let filter = JournalFilter(search: search, sort: sort)
        let result = filter.apply(to: h.brews, alreadyNewestFirst: true)
        #expect(result.map(\.id) == filter.apply(to: h.brews).map(\.id))
      }
    }
  }

  @Test("search reads notes, method, grind and bean names")
  func search() throws {
    let h = try Harness()
    #expect(JournalFilter(search: "sweet").apply(to: h.brews).count == 1)
    #expect(JournalFilter(search: "press").apply(to: h.brews).count == 1)
    #expect(JournalFilter(search: "guji").apply(to: h.brews).count == 2)
    #expect(JournalFilter(search: "  ").apply(to: h.brews).count == 4)
    #expect(JournalFilter(search: "zzzz").apply(to: h.brews).isEmpty)
    #expect(JournalFilter(search: "zzzz").isNarrowing)
  }

  @Test("search follows the recipe name shown on the card after unlinking")
  func snapshotSearch() throws {
    let h = try Harness()
    let recipe = Recipe(name: "Sunday bloom", doseG: 15, waterG: 250)
    h.container.mainContext.insert(recipe)
    let brew = h.brews[0]
    brew.recipe = recipe
    brew.snapshotRecipe()
    recipe.name = "Current blend"
    let filter = JournalFilter(search: "  sunday ")
    #expect(filter.apply(to: h.brews).isEmpty)
    #expect(JournalFilter(search: "current").apply(to: h.brews).count == 1)
    brew.recipe = nil
    #expect(filter.apply(to: h.brews).map(\.id) == [brew.id])
    brew.recipeSnapshotJSON = Data([0xff])
    #expect(filter.apply(to: h.brews).isEmpty)
  }

  @Test("journal finds a deleted recipe after reopening the store")
  func deletedRecipeSearch() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("journal.store")
    do {
      let container = try NextCupContainer.make(url: url)
      let context = container.mainContext
      let recipe = Recipe(name: "Sunday bloom", doseG: 15, waterG: 250)
      let brew = Brew(date: .now)
      context.insert(recipe)
      context.insert(brew)
      brew.recipe = recipe
      brew.snapshotRecipe()
      try context.save()
      context.delete(recipe)
      try context.save()
    }
    let reopened = try NextCupContainer.make(url: url)
    let brews = try reopened.mainContext.fetch(FetchDescriptor<Brew>())
    #expect(brews.count == 1)
    #expect(brews.first?.recipe == nil)
    #expect(JournalFilter(search: "sunday").apply(to: brews).count == 1)
  }

  @Test("method and bean filters combine with search")
  func filters() throws {
    let h = try Harness()
    #expect(JournalFilter(methodID: h.pour.id).apply(to: h.brews).count == 3)
    #expect(JournalFilter(beanName: "Colombia Huila").apply(to: h.brews).count == 1)
    let both = JournalFilter(search: "sour", methodID: h.pour.id, beanName: "Ethiopia Guji")
    #expect(both.apply(to: h.brews).count == 1)
    #expect(
      JournalFilter(methodID: h.press.id, beanName: "Ethiopia Guji").apply(to: h.brews).isEmpty)
  }

  @Test("highest grade puts unrated brews last and ties by date")
  func topGrade() throws {
    let h = try Harness()
    let result = JournalFilter(sort: .topGrade).apply(to: h.brews)
    #expect(result.map(\.ratingTenths) == [8, 6, 4, nil])
    let oldest = JournalFilter(sort: .oldest).apply(to: h.brews)
    #expect(oldest.first?.date == h.brews.last?.date)
  }
}
