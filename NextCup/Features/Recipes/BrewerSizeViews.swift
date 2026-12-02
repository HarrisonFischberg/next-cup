import SwiftData
import SwiftUI

/// Asked the first time an AI recipe is made for a method with sizes: which one the user owns,
/// so the AI never writes more water than it holds. Skipping assumes the most common size.
struct BrewerSizeQuestion: View {
  let method: BrewMethod
  let done: () -> Void

  private var key: String { method.builtInKey ?? "" }

  var body: some View {
    let fallback = BrewerCapacity.defaultSize(for: key)
    NavigationStack {
      List {
        Section {
          ForEach(BrewerCapacity.sizes(for: key)) { size in
            Button {
              pick(size)
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(size.name).font(DS.Font.headline).foregroundStyle(DS.ink)
                Text(BrewerSizeQuestion.holds(size, methodKey: key)).font(.footnote)
                  .foregroundStyle(DS.ink2)
              }
              .frame(maxWidth: .infinity, minHeight: DS.Size.control, alignment: .leading)
              .contentShape(Rectangle())
            }
            .accessibilityIdentifier("brewerSize.\(size.id)")
          }
        } header: {
          Text("Which size is your \(method.name.lowercased())?")
        } footer: {
          Text(
            "Brews are kept within what it holds, so it never overflows. Change it any time "
              + "on the Start brew page or in Settings > Brewer sizes.")
        }
        .listRowBackground(DS.paper)
        if let fallback {
          Section {
            Button("Not sure, use the \(fallback.name)") { pick(fallback) }
              .frame(minHeight: DS.Size.control)
              .accessibilityIdentifier("brewerSize.skip")
          } footer: {
            Text("The \(fallback.name) is the most common size.")
          }
          .listRowBackground(DS.paper)
        }
      }
      .scrollContentBackground(.hidden)
      .background(DS.bg)
      .navigationTitle("Brewer size")
      .navigationBarTitleDisplayMode(.inline)
    }
    .accessibilityIdentifier("brewerSize.question")
  }

  private func pick(_ size: BrewerSize) {
    BrewerCapacity.choose(size, for: key)
    Feedback.selection()
    done()
  }

  /// "Holds about 410 g closed, 480 g while pouring".
  static func holds(_ size: BrewerSize, methodKey: String) -> String {
    switch BrewerCapacity.methods[methodKey]?.kind {
    case .switchable:
      "Holds about \(BrewerFit.grams(size.heldG)) g closed, \(BrewerFit.grams(size.pourG)) g "
        + "while pouring"
    case .pourThrough: "Holds about \(BrewerFit.grams(size.pourG)) g at once"
    default: "Holds about \(BrewerFit.grams(size.heldG)) g"
    }
  }
}

/// Settings > Brewer sizes: the size of each brewer that has sizes.
struct BrewerSizesView: View {
  @Query(sort: \BrewMethod.sortOrder) private var methods: [BrewMethod]

  var body: some View {
    Form {
      Section {
        ForEach(methods.filter { !BrewerCapacity.sizes(for: $0.builtInKey).isEmpty }) { method in
          BrewerSizePicker(method: method)
          BrewerAddOnRow(method: method)
        }
      } footer: {
        Text(
          "Every brew is kept within what your brewer holds. A brewer you have not set uses "
            + "its most common size. You can also change it on the Start brew page. Fitted "
            + "something that changes what it holds or how fast it drains? Add it under the "
            + "brewer and measure it with a test pour.")
      }
      .listRowBackground(DS.paper)
    }
    .scrollContentBackground(.hidden)
    .background(DS.bg)
    .navigationTitle("Brewer sizes")
    .accessibilityIdentifier("settings.brewerSizes.list")
  }
}

private struct BrewerSizePicker: View {
  let method: BrewMethod
  @AppStorage private var sizeID: String

  init(method: BrewMethod) {
    self.method = method
    let key = method.builtInKey ?? ""
    _sizeID = AppStorage(
      wrappedValue: BrewerCapacity.defaultSize(for: key)?.id ?? "",
      BrewerCapacity.storageKey(key))
  }

  var body: some View {
    let key = method.builtInKey ?? ""
    Picker(method.name, selection: $sizeID) {
      ForEach(BrewerCapacity.sizes(for: key)) { size in
        Text(size.name).tag(size.id)
      }
    }
    .frame(minHeight: DS.Size.control)
    .accessibilityIdentifier("settings.brewerSize.\(key)")
  }
}

/// Opens the brewer's insert or add-on, and says which one is fitted.
private struct BrewerAddOnRow: View {
  let method: BrewMethod
  /// Read so the row redraws when the add-on is changed on its page.
  @AppStorage private var stored: Data?

  init(method: BrewMethod) {
    self.method = method
    _stored = AppStorage(BrewerAddOn.storageKey(method.builtInKey ?? ""))
  }

  var body: some View {
    let key = method.builtInKey ?? ""
    _ = stored
    return NavigationLink {
      BrewerAddOnView(methodKey: key, methodName: method.name)
    } label: {
      LabeledContent("Insert or add-on", value: BrewerAddOnView.summary(for: key))
        .font(.subheadline)
        .frame(minHeight: DS.Size.control)
    }
    .accessibilityIdentifier("settings.brewerAddOn.\(key)")
  }
}

/// Under a recipe: "Fits your Hario Switch 03 (max ~410 g closed)" on an AI recipe, or a
/// warning on any recipe that would overfill the user's brewer. Nothing for brewers without
/// sizes.
struct BrewerFitLine: View {
  let draft: RecipeDraft
  let methodKey: String?
  let isAI: Bool

  var body: some View {
    if let fit = BrewerFit.current(methodKey) {
      if let overfill = fit.overfills(draft).first {
        StateBanner(kind: .error, message: fit.warning(overfill))
          .accessibilityIdentifier("recipe.fit.warning")
      } else if isAI {
        Label(fit.fitsLine, systemImage: "checkmark.circle")
          .font(.footnote).foregroundStyle(DS.ink2)
          .accessibilityIdentifier("recipe.fit")
      }
    }
  }

  /// AI recipes are credited "AI, …" or named "… (AI)".
  static func isAI(name: String, credit: String?) -> Bool {
    credit?.hasPrefix("AI") == true || name.hasSuffix("(AI)")
  }
}
