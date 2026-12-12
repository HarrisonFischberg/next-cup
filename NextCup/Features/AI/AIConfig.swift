import Foundation
import Security
import Synchronization

/// AI provider keys, held in the Keychain for this device only (blueprint §1).
/// One generic-password item per provider; `DataEraser` clears them on delete all.
struct KeychainStore: Sendable {
  var service = "app.rarecreatures.nextcup.ai"

  enum KeychainError: Error, LocalizedError, Equatable {
    case failed(OSStatus)
    var errorDescription: String? {
      switch self {
      case .failed(let status): "The Keychain refused the request (code \(status))."
      }
    }
  }

  private func query(_ provider: AIProvider) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service,
      kSecAttrAccount: provider.rawValue,
    ]
  }

  /// What the Keychain last answered for each key, for as long as the app runs. The Keychain
  /// cannot be read while the iPhone is locked, and a recipe asked for on save is often sent
  /// after the lock: the key read while it was unlocked is used. It also spares views a
  /// Keychain read on every redraw. Never written anywhere; a failed read is not remembered.
  private static let known = Mutex<[String: String?]>([:])

  private func slot(_ provider: AIProvider) -> String { "\(service)/\(provider.rawValue)" }

  /// Forgets every remembered key, after the Keychain is emptied behind this type's back.
  static func forgetAll() { known.withLock { $0.removeAll() } }

  func key(for provider: AIProvider) throws -> String? {
    if let remembered = Self.known.withLock({ $0[slot(provider)] }) { return remembered }
    var request = query(provider)
    request[kSecReturnData] = true
    request[kSecMatchLimit] = kSecMatchLimitOne
    var result: CFTypeRef?
    let found: String?
    switch SecItemCopyMatching(request as CFDictionary, &result) {
    case errSecSuccess: found = (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    case errSecItemNotFound: found = nil
    case let status: throw KeychainError.failed(status)
    }
    Self.known.withLock { $0[slot(provider)] = .some(found) }
    return found
  }

  /// Apple's on-device model needs no key.
  func hasKey(for provider: AIProvider) -> Bool {
    provider == .apple || ((try? key(for: provider)) ?? nil) != nil
  }

  func setKey(_ key: String, for provider: AIProvider) throws {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return try removeKey(for: provider) }
    let attributes: [CFString: Any] = [
      kSecValueData: Data(trimmed.utf8),
      kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    var status = SecItemUpdate(query(provider) as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query(provider).merging(attributes) { $1 } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw KeychainError.failed(status) }
    Self.known.withLock { $0[slot(provider)] = .some(trimmed) }
  }

  func removeKey(for provider: AIProvider) throws {
    Self.known.withLock { $0[slot(provider)] = nil }
    let status = SecItemDelete(query(provider) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError.failed(status)
    }
  }
}

/// Non-secret AI preferences (blueprint §5): disclosure version accepted and
/// the provider and model chosen for each feature. Never holds a key.
struct AIPreferences {
  /// Bump when the disclosure text changes so it is shown again.
  static let disclosureVersion = 12
  /// Acceptance is per provider: the text names who receives the data.
  static func disclosureKey(_ provider: AIProvider) -> String {
    "ai.disclosure.\(provider.rawValue).version"
  }

  var defaults: UserDefaults = .standard
  /// With nothing chosen, features use Apple's on-device model when this iPhone has it.
  var appleAvailable = AppleIntelligence.isAvailable

  static let effortKey = "ai.effort"

  /// "low", "medium" or "high" for every feature; nil leaves the provider's default.
  var effort: String? {
    get { defaults.string(forKey: Self.effortKey).flatMap { $0.isEmpty ? nil : $0 } }
    nonmutating set { defaults.set(newValue, forKey: Self.effortKey) }
  }

  /// Nothing leaves the device with Apple's model, so there is nothing to disclose.
  func hasAcceptedDisclosure(for provider: AIProvider) -> Bool {
    provider == .apple
      || defaults.integer(forKey: Self.disclosureKey(provider)) >= Self.disclosureVersion
  }

  func acceptDisclosure(for provider: AIProvider) {
    defaults.set(Self.disclosureVersion, forKey: Self.disclosureKey(provider))
  }

  static func providerKey(_ feature: AIFeature) -> String { "ai.provider.\(feature.rawValue)" }
  static func modelKey(_ feature: AIFeature) -> String { "ai.model.\(feature.rawValue)" }

  /// The user's pick, else Apple's on-device model where there is one; a cloud model is
  /// never guessed (blueprint §3b).
  func modelID(for feature: AIFeature) -> String? {
    if let chosen = defaults.string(forKey: Self.modelKey(feature)), !chosen.isEmpty {
      return chosen
    }
    return provider(for: feature) == .apple ? AppleIntelligence.modelID : nil
  }

  func provider(for feature: AIFeature) -> AIProvider? {
    defaults.string(forKey: Self.providerKey(feature)).flatMap(AIProvider.init(rawValue:))
      ?? (appleAvailable ? .apple : nil)
  }

  /// Whether the user ever picked a provider; until then a saved key takes over.
  var hasChosenProvider: Bool { defaults.string(forKey: Self.providerKey(.diagnosis)) != nil }

  /// The model a newly saved key starts on, from the provider's own list (never a guessed
  /// id): Anthropic's newest Sonnet, else its newest model (the list is newest first); for
  /// OpenAI the highest-numbered general GPT chat model.
  static func defaultModel(from list: [String], for provider: AIProvider) -> String? {
    switch provider {
    case .anthropic: return list.first { $0.contains("sonnet") } ?? list.first
    case .openAI:
      let skip = [
        "audio", "realtime", "transcribe", "tts", "search", "image", "instruct", "mini", "nano",
      ]
      return list.filter { id in id.hasPrefix("gpt-") && !skip.contains { id.contains($0) } }
        .sorted { $0.localizedStandardCompare($1) == .orderedDescending }.first ?? list.first
    case .apple: return nil
    }
  }

  func setChoice(_ provider: AIProvider, model: String, for feature: AIFeature) {
    defaults.set(provider.rawValue, forKey: Self.providerKey(feature))
    defaults.set(
      model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.modelKey(feature))
  }
}

extension AIProvider {
  var title: String {
    switch self {
    case .anthropic: "Anthropic"
    case .openAI: "OpenAI"
    case .apple: "Apple"
    }
  }

  /// The providers that take a key.
  static let keyed: [AIProvider] = [.anthropic, .openAI]
}

extension AIFeature {
  /// Exactly what one request of this feature sends, shown in the disclosure. A test
  /// compares these words with the payload builders.
  var sends: String {
    switch self {
    case .diagnosis:
      "When you tap Tune on Start brew, the recipe name, brewer and that batch's dose, water, temperature and time. When you tap Improve with AI on a recipe, its name, brewer, the name of the grinder you used last, dose, water, temperature, time, every step with its instruction, and your note. When you tap Create with AI, the brewer and grinder you pick and what you type; first the provider searches the web with those words for popular recipes, which it may charge as searches. When you tap Ask AI for Next Cup, that brew's date, method, recipe name and steps, bean name, roaster, roast, origin, process and bag flavors, dose, water, grinder and grind, temperature, time, taste, rating and your notes, plus up to 8 of your other brews with the same method (same bean or similar dose and water first), each with its date, recipe name, bean name, roaster and roast, dose, water, grinder and grind, temperature, time, taste, rating and notes; first the provider searches the web with the brewer, grinder, roast and taste only. When you save a brew with a taste or rating, and it is your newest with that method, the same is sent without a tap, with only your rated or tasted brews of that method and a similar dose and water, to write your Next Cup on the Brew tab. You can turn this off in Settings → AI. When you ask for brew advice on a bean (offered after you scan a bag), the bean's name, roaster, roast, origin, process and bag flavors, what you want it to taste like, the names and styles of your brewers, and the name and settings of the grinder you used last. Every request for a recipe (Improve with AI, Create with AI, Ask AI for Next Cup, your automatic Next Cup and brew advice) also sends the size of that brewer you picked in Settings → Brewer sizes, or its most common size, and how much water it holds."
    case .insights:
      "Up to the 8 most recent brews of one coffee, each with its date, method, bean origin, process and roast, dose, water, grind, temperature, time, taste, rating and your notes."
    case .bagRecognition:
      "One photo of a coffee bag, with location and camera data removed, and a fixed instruction."
    case .photoInterpretation:
      "One photo of a coffee, with location and camera data removed, and a fixed instruction."
    case .paperImport:
      "One photo of a handwritten journal page, in full, with location and camera data removed. Everything written on the page is sent."
    }
  }

  var title: String {
    switch self {
    case .diagnosis: "Brew diagnosis"
    case .photoInterpretation: "Photo interpretation"
    case .bagRecognition: "Bag recognition"
    case .insights: "Insights"
    case .paperImport: "Paper import"
    }
  }
}
