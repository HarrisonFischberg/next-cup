import Foundation

/// Something the user fitted to a brewer that changes what it holds or how fast it drains: a
/// metal filter insert, a flow restrictor, a different base. Its numbers are measured by the
/// user (a test pour) or typed, never guessed: one per built-in method, kept in `UserDefaults`
/// beside the brewer's size.
struct BrewerAddOn: Codable, Equatable {
  var name = ""
  /// The product's page, as typed. Only ever opened in the browser; the app does not read it.
  var link = ""
  /// Off on the days it is taken out: the numbers are kept and the stock brewer is used.
  var isOn = true
  /// Measured: the most water the brewer holds with it fitted (valve closed on a switchable).
  /// Nil keeps the size's own.
  var heldG: Double?
  /// Measured: plain water, `drainedG` of it, took this long to drain through the brewer with
  /// a rinsed paper filter and no coffee.
  var drainS: Int?
  var drainedG: Double?

  /// Plain water through a stock dripper and a rinsed paper filter, in grams a second.
  /// Assumption: a V60 or Switch passes 300 g in roughly 15 s. Only what the add-on adds to
  /// that is ever added to a brew, so a guess that is a little off moves a finish by seconds.
  static let stockGPerS = 20.0

  static func storageKey(_ methodKey: String) -> String { "brewer.addon.\(methodKey)" }

  static func saved(for methodKey: String?, defaults: UserDefaults = .standard) -> BrewerAddOn? {
    guard let methodKey, let data = defaults.data(forKey: storageKey(methodKey)) else {
      return nil
    }
    return try? JSONDecoder().decode(BrewerAddOn.self, from: data)
  }

  /// Nil removes it.
  static func save(
    _ addOn: BrewerAddOn?, for methodKey: String, defaults: UserDefaults = .standard
  ) {
    if let addOn, let data = try? JSONEncoder().encode(addOn) {
      defaults.set(data, forKey: storageKey(methodKey))
    } else {
      defaults.removeObject(forKey: storageKey(methodKey))
    }
  }

  /// Nothing typed or measured: not worth keeping.
  var isEmpty: Bool {
    name.trimmingCharacters(in: .whitespaces).isEmpty
      && link.trimmingCharacters(in: .whitespaces).isEmpty && heldG == nil && drainS == nil
  }

  /// "Copper filter", or "add-on" when it was never named.
  var shownName: String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "add-on" : trimmed
  }

  /// The link as a web address that can be opened; nil for anything else.
  var url: URL? {
    let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
    let full = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http", url.host?.contains(".") == true
    else { return nil }
    return url
  }

  /// The size with this fitted. What it takes up closed it also takes up while pouring, so
  /// the open limit falls by the same amount (and never under the closed one).
  func applied(to size: BrewerSize) -> BrewerSize {
    let held = heldG ?? size.heldG
    return BrewerSize(
      id: size.id, name: "\(size.name) with \(shownName)", heldG: held,
      pourG: max(held, size.pourG - (size.heldG - held)))
  }

  /// Seconds each gram takes to drain beyond what the stock brewer needs; nil when no drain
  /// was measured or it is no slower.
  var extraSPerG: Double? {
    guard let drainS, let drainedG, drainS > 0, drainedG > 0 else { return nil }
    let extra = Double(drainS) / drainedG - 1 / Self.stockGPerS
    return extra > 0 ? extra : nil
  }

  /// "330 g of plain water takes about 55 s to drain"; nil when no drain was measured.
  var drainLine: String? {
    guard let drainS, let drainedG, drainS > 0, drainedG > 0 else { return nil }
    return "\(Int(drainedG.rounded())) g of plain water takes about \(drainS) s to drain"
  }
}
