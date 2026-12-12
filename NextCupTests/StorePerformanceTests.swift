import Foundation
import NextCupKit
import SwiftData
import Testing

@testable import NextCup

private let measuringPerformance: Bool = {
  let flag = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("docs/perf/.measure")
  return FileManager.default.fileExists(atPath: flag.path)
}()

/// Before/after numbers for docs/perf: data-layer work a heavy user's journal makes slow.
/// Each line printed starts with `PERF`. Runs only while `docs/perf/.measure` exists, in a
/// Release build (see docs/perf/2026-12-11.md for the command).
@Suite(.serialized, .enabled(if: measuringPerformance)) @MainActor
struct StorePerformanceTests {

  /// A store on disk, as on a phone: an in-memory one hides the cost of reading rows.
  private func makeStore(brews: Int, photos: Bool = false) throws -> (Store, ModelContainer, URL) {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("perf-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let container = try NextCupContainer.make(url: folder.appendingPathComponent("perf.store"))
    let context = container.mainContext
    let methods = (0..<6).map { index in
      let method = BrewMethod(name: "Method \(index)")
      context.insert(method)
      return method
    }
    let photo = photos ? Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }) : nil
    let beans = (0..<30).map { index in
      let bean = Bean(name: "Bean \(index)")
      bean.photo = photo
      context.insert(bean)
      return bean
    }
    for index in 0..<brews {
      let brew = Brew(date: Date.now.addingTimeInterval(-Double(index) * 8 * 3600))
      brew.doseG = 15 + Double(index % 6)
      brew.waterG = 250 + Double(index % 5) * 10
      brew.ratingTenths = 50 + index % 50
      brew.verdict = .balanced
      brew.notes = index % 3 == 0 ? "Sweet, juicy, a little sharp at the end. Try finer." : ""
      brew.method = methods[index % methods.count]
      let part = BrewBean(grams: 15, beanNameSnapshot: beans[(index / 12) % 30].name)
      part.bean = beans[(index / 12) % 30]
      brew.beans = [part]
      context.insert(brew)
    }
    try context.save()
    return (Store(context: context), container, folder)
  }

  /// Median of `runs`, in milliseconds.
  private func median(_ runs: Int = 15, _ work: () throws -> Void) rethrows -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
      let start = ContinuousClock.now
      try work()
      let took = ContinuousClock.now - start
      times.append(Self.ms(took))
    }
    return times.sorted()[runs / 2]
  }

  private static func ms(_ time: Duration) -> Double {
    Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1e3
  }

  private func report(_ name: String, _ ms: Double) {
    print("PERF \(name): \(String(format: "%.2f", ms)) ms")
  }

  @Test(arguments: [1000, 5000]) func savingABrew(brews: Int) throws {
    let (store, container, folder) = try makeStore(brews: brews)
    defer { try? FileManager.default.removeItem(at: folder) }
    _ = container
    let ms = try median {
      let id = UUID()
      try store.upsert(Brew.self, id: id, make: { Brew(id: id) }, update: { $0.notes = "new" })
      _ = store.save()
    }
    report("save one new brew, \(brews) brews", ms)
  }

  @Test(arguments: [1000, 5000]) func importingAPageOfBrews(brews: Int) throws {
    let (store, container, folder) = try makeStore(brews: brews)
    defer { try? FileManager.default.removeItem(at: folder) }
    _ = container
    let ms = try median(5) {
      for _ in 0..<20 {
        let id = UUID()
        try store.upsert(Brew.self, id: id, make: { Brew(id: id) }, update: { $0.notes = "page" })
      }
      _ = store.save()
    }
    report("upsert 20 brews (a journal page), \(brews) brews", ms)
  }

  @Test(arguments: [1000, 5000]) func resumingNextCup(brews: Int) throws {
    let (store, container, folder) = try makeStore(brews: brews)
    defer { try? FileManager.default.removeItem(at: folder) }
    var newest = FetchDescriptor<Brew>(sortBy: [SortDescriptor(\.date, order: .reverse)])
    newest.fetchLimit = 1
    let brew = try #require(try container.mainContext.fetch(newest).first)
    let defaults = try #require(UserDefaults(suiteName: "perf.\(UUID().uuidString)"))
    let ms = median {
      defaults.set(brew.id.uuidString, forKey: NextCupAuto.pendingKey)
      // Stops at the notice, after the lookups being measured and before any AI.
      let auto = NextCupAuto(
        defaults: defaults, notice: { .anthropic }, available: { false },
        ask: { _, _ in throw AIError.cancelled })
      auto.resume(store: store)
    }
    report("Next Cup resume on return to the app, \(brews) brews", ms)
  }

  @Test func dailyBackupOnTheMainActor() async throws {
    let (_, container, folder) = try makeStore(brews: 1000, photos: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let defaults = try #require(UserDefaults(suiteName: "perf.\(UUID().uuidString)"))
    var times: [Double] = []
    for _ in 0..<5 {
      let backups = BackupStore(directory: folder.appendingPathComponent(UUID().uuidString))
      let start = ContinuousClock.now
      let job = BackupStatus.runDaily(container, defaults: defaults, backups: backups)
      let took = ContinuousClock.now - start
      times.append(Self.ms(took))
      await job?.value
      #expect(backups.list().count == 1)
    }
    report("daily backup, main thread blocked, 1000 brews + 30 photos", times.sorted()[2])
  }

  @Test func seedingAtLaunchWithNothingNew() throws {
    let container = try NextCupContainer.make(inMemory: true)
    let defaults = try #require(UserDefaults(suiteName: "perf.\(UUID().uuidString)"))
    let seeder = BuiltInSeeder(store: Store(context: container.mainContext), defaults: defaults)
    _ = seeder.seed(try BuiltInContent(bundle: .main))
    let ms = try median {
      _ = seeder.seed(try BuiltInContent(bundle: .main))
    }
    report("built-in seed check at every launch", ms)
  }

  @Test func askingWhichAIWouldAnswer() {
    let ms = median {
      for _ in 0..<100 { _ = DirectAI.route }
    }
    report("DirectAI.route x100 (Keychain read each)", ms)
  }
}
