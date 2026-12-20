import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// Keeps tomorrow's recipe ready: saving a tasted or rated brew asks the same AI as "Ask AI for
/// Next Cup" and writes the answer straight to the bag and method’s Next Cup on the Brew tab. It runs
/// only with AI set up, with the provider's notice accepted and with the Settings → AI switch on.
/// The Brew tab shows how it is going. The brew waits in `pendingKey` until it is answered, so a
/// run iOS stops in the background picks up on the next return to the app.
@MainActor
@Observable
final class NextCupAuto {
  static let enabledKey = "ai.nextCup.auto"
  static let pendingKey = "ai.nextCup.pendingBrew"

  private static let queueKey = "ai.nextCup.waitingBrews"

  enum Status: Equatable {
    case idle, working
    case failed(String)
    case needsNotice(AIProvider)
  }

  private(set) var status = Status.idle
  private(set) var job: Task<Void, Never>?
  private var run: UUID?
  private var lastBrew: UUID?

  private let defaults: UserDefaults
  private let notice: @MainActor () -> AIProvider?
  private let available: @MainActor () -> Bool
  private let ask: @MainActor (Brew, Store) async throws -> NextCupAI.Outcome

  init(
    defaults: UserDefaults = .standard,
    notice: @escaping @MainActor () -> AIProvider? = { DirectAI.pendingDisclosure },
    // UI tests run in memory and must not reach the real AI.
    available: @escaping @MainActor () -> Bool = {
      !AppBootstrap.usesInMemoryStore && RecipeReviewAI.isAvailable
    },
    ask: (@MainActor (Brew, Store) async throws -> NextCupAI.Outcome)? = nil
  ) {
    self.defaults = defaults
    self.notice = notice
    self.available = available
    self.ask = ask ?? { try await NextCupAI.ask(about: $0, store: $1, sameCategoryOnly: true) }
  }

  static let shared = make()

  private static func make() -> NextCupAuto {
    #if DEBUG
      if NextCupAI.fakesAnswer {
        return NextCupAuto(
          notice: { nil }, available: { true },
          ask: { brew, store in
            let answer = NextCupAI.fakeAnswer(for: NextCupAI.base(for: brew, store: store))
            return try await NextCupAI.ask(
              about: brew, store: store, sameCategoryOnly: true, research: { _ in nil },
              send: { _ in
                try await Task.sleep(for: .seconds(1))
                return (answer, "Test answer")
              })
          })
      }
    #endif
    return NextCupAuto()
  }

  private var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

  /// A reviewed brew that is the method's newest. Editing or back-filling an older cup must not
  /// replace a recipe made from a later one.
  static func applies(to brew: Brew, among brews: [Brew]) -> Bool {
    guard brew.isReviewed, let method = brew.method?.id else { return false }
    let link = brew.nextCupLink
    return !brews.contains {
      $0.id != brew.id && $0.method?.id == method && $0.date > brew.date && $0.nextCupLink == link
    }
  }

  private var waiting: [String] {
    get { defaults.stringArray(forKey: Self.queueKey) ?? [] }
    set { defaults.set(newValue, forKey: Self.queueKey) }
  }

  /// Save in order, keeping a second bag from cancelling the first bag’s answer.
  func brewReviewed(_ id: UUID, store: Store) {
    guard isEnabled else { return }
    if let pending = defaults.string(forKey: Self.pendingKey), pending != id.uuidString {
      if !waiting.contains(id.uuidString) { waiting.append(id.uuidString) }
    } else {
      stop()
      defaults.set(id.uuidString, forKey: Self.pendingKey)
    }
    resume(store: store)
  }

  /// Skip deleted and superseded cups before asking the provider.
  func resume(store: Store) {
    guard job == nil else { return }
    guard isEnabled else { return cancel() }
    while true {
      if defaults.string(forKey: Self.pendingKey) == nil {
        guard let next = waiting.first else { return }
        defaults.set(next, forKey: Self.pendingKey)
        waiting.removeFirst()
      }
      if let id = defaults.string(forKey: Self.pendingKey).flatMap(UUID.init(uuidString:)),
        let brew = try? store.find(Brew.self, id: id), isCurrent(brew, store: store)
      {
        lastBrew = id
        prepare(brew, store: store)
        return
      }
      finish(.idle)
    }
  }

  private func isCurrent(_ brew: Brew, store: Store) -> Bool {
    let date = brew.date
    let later =
      (try? store.context.fetch(FetchDescriptor<Brew>(predicate: #Predicate { $0.date > date })))
      ?? []
    return Self.applies(to: brew, among: later)
  }

  private func prepare(_ brew: Brew, store: Store) {
    // Route would quietly fall to Apple's model here, but the user picked a provider: ask first.
    if let provider = notice() {
      status = .needsNotice(provider)
      return
    }
    guard available() else { return cancel() }
    start(brew, store: store)
  }

  func retry(store: Store) {
    if let lastBrew { defaults.set(lastBrew.uuidString, forKey: Self.pendingKey) }
    stop()
    resume(store: store)
  }

  /// Stops the run and forgets the brew: the switch went off, the notice was declined, or the
  /// data is being erased.
  func cancel() {
    waiting = []
    lastBrew = nil
    stop()
    finish(.idle)
  }

  private func stop() {
    job?.cancel()
    job = nil
    run = nil
  }

  private func finish(_ next: Status) {
    defaults.removeObject(forKey: Self.pendingKey)
    status = next
  }

  private func start(_ brew: Brew, store: Store) {
    status = .working
    let token = UUID()
    run = token
    let id = brew.id
    let source = brew.nextCupLink
    let method = brew.method?.id
    // Most people lock the phone right after saving, so ask iOS for the time it allows.
    let background = UIApplication.shared.beginBackgroundTask(withName: "Next Cup") { [weak self] in
      self?.job?.cancel()
    }
    job = Task {
      defer { UIApplication.shared.endBackgroundTask(background) }
      do {
        let outcome = try await ask(brew, store)
        try Task.checkCancellation()
        guard run == token, let current = try? store.find(Brew.self, id: id),
          current.nextCupLink == source, current.method?.id == method,
          isCurrent(current, store: store)
        else {
          throw CancellationError()
        }
        if case .failure(let failure) = NextCupAI.save(outcome.draft, store: store) {
          throw failure
        }
        job = nil
        finish(.idle)
      } catch {
        guard run == token else { return }
        job = nil
        failed(error)
      }
      if status == .idle && !Task.isCancelled { resume(store: store) }
    }
  }

  private func failed(_ error: Error) {
    // iOS ended the background time: the brew stays waiting for the return to the app.
    if Task.isCancelled {
      status = .idle
    } else if error is CancellationError {
      finish(.idle)
    } else if case AIError.offline = error {
      // Cost nothing and may work later, so it stays waiting too.
      status = .failed(NextCupAIView.message(for: error))
    } else {
      finish(.failed(NextCupAIView.message(for: error)))
    }
  }
}
