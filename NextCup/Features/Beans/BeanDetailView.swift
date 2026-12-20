import NextCupKit
import SwiftData
import SwiftUI

/// Opens a bean by id. A link to a bean that no longer exists lands on a screen
/// that says so, never on a blank detail.
struct BeanDestination: View {
  let link: DeepLink
  let beanID: UUID
  @Environment(\.modelContext) private var context

  var body: some View {
    if let bean = try? Store(context: context).find(Bean.self, id: beanID) {
      BeanDetailView(bean: bean).background {
        Color.clear.accessibilityElement().accessibilityIdentifier(link.identifier)
      }
    } else {
      ScrollView {
        EmptyState(
          title: "Bean not found",
          message: "This bean is no longer in your library. It may have been deleted.")
      }
      .background(DS.bg)
      .navigationTitle(link.screenName)
      .navigationBarTitleDisplayMode(.inline)
      .accessibilityIdentifier(link.identifier)
    }
  }
}

/// S04: one bean. Where it is from, how fresh it is, how much is left (with a
/// manual correction), its status, and every brew that used it.
struct BeanDetailView: View {
  let bean: Bean

  @Environment(\.modelContext) private var context
  @Environment(\.dynamicTypeSize) private var dts
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue
  @State private var editor: BeanEditorTarget?
  @State private var adviceShown = false
  @State private var askShown = false
  @State private var correcting = false
  @State private var correctionText = ""
  @State private var error: String?

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  private var service: BeanService { BeanService(store: Store(context: context)) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: DS.Space.lg) {
        if let error {
          StateBanner(kind: .error, message: error, actionTitle: "Dismiss") { self.error = nil }
            .accessibilityIdentifier("bean.error")
        }
        header
        readouts
        // A bean saved from the shop shelf: the three brews wait here until it is first brewed.
        if beanBrews.isEmpty { adviceCard } else { brewHelp }
        if let trend { trendLine(trend) }
        BestSoFarCard(summary: bean.bestSoFar, units: units)
        attributes
        if !BeanDetailsAI.pending(for: bean).isEmpty { aiSuggestion }
        if !bean.bagFlavorNotes.isEmpty { flavor }
        if let data = bean.photo, let image = DecodedPhoto.image(data) { bagPhoto(image) }
        freezer
        brews
      }
      .padding(DS.Space.lg)
    }
    .background(DS.bg)
    .safeAreaInset(edge: .bottom, spacing: 0) { brewBar }
    .navigationTitle(bean.name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Brew advice", systemImage: "sparkles") { adviceShown = true }
          .accessibilityHint("Pick how you want it to taste and get three ways to brew it")
          .accessibilityIdentifier("bean.advice")
      }
      ToolbarItem(placement: .primaryAction) {
        Button("Edit") { editor = .edit(bean.id) }
          .accessibilityIdentifier("bean.edit")
      }
    }
    .sheet(item: $editor) { target in
      BeanEditorView(target: target) { editor = nil }
    }
    .sheet(isPresented: $adviceShown) {
      BeanBrewAdviceView(bean: bean) { adviceShown = false }
    }
    .sheet(isPresented: $askShown) {
      AIAskView(
        model: AIAskModel(feature: .insights, brews: beanBrews, context: context),
        close: { askShown = false })
    }
    .alert("Correct the amount left", isPresented: $correcting) {
      TextField("Amount left", text: $correctionText).keyboardType(.decimalPad)
      Button("Cancel", role: .cancel) {}
      Button("Save", action: applyCorrection)
    } message: {
      Text(
        "Weigh the bag and enter what is left in \(units.weight == .grams ? "grams" : "ounces").")
    }
  }

  // MARK: Brew this bean

  private var adviceCard: some View {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      Label("Three ways to brew it", systemImage: "sparkles")
        .font(DS.Font.headline).foregroundStyle(DS.ink)
        .accessibilityAddTraits(.isHeader)
      Text(
        "Say how you want it to taste and get three brews for your brewers. Save one as your Next Cup to brew now or later."
      )
      .font(.subheadline).foregroundStyle(DS.ink2)
      SteelButton(title: "Get 3 brews", kind: .secondary) { adviceShown = true }
        .accessibilityIdentifier("bean.adviceCard")
    }
    .padding(DS.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .panel(DS.paper)
  }

  /// Saved brews that used this bean, newest first.
  private var beanBrews: [Brew] {
    (bean.brewUses ?? []).compactMap(\.brew).sorted { $0.date > $1.date }
  }

  /// Once brewed: other brews from AI, and questions about this coffee from its brews.
  private var brewHelp: some View {
    PaperBox {
      VStack(spacing: 0) {
        helpRow("Other ways to brew this bean", "arrow.triangle.branch") { adviceShown = true }
          .accessibilityHint("Asks AI for three brews for this bean")
          .accessibilityIdentifier("bean.otherWays")
        Hairline()
        helpRow("Ask AI about this coffee", "sparkles") { askShown = true }
          .accessibilityHint("Asks AI about your brews of this bean")
          .accessibilityIdentifier("bean.insights")
      }
    }
  }

  private func helpRow(
    _ title: String, _ symbol: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: DS.Space.md) {
        Image(systemName: symbol).foregroundStyle(DS.accent).frame(width: 24)
          .accessibilityHidden(true)
        Text(title.dsTitle).font(DS.Font.headline).foregroundStyle(DS.ink)
        Spacer(minLength: DS.Space.sm)
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
          .foregroundStyle(DS.ink2).accessibilityHidden(true)
      }
      .padding(.horizontal, DS.Space.md)
      .frame(maxWidth: .infinity, minHeight: DS.Size.control, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(PressableStyle())
  }

  /// The brew to repeat: the best graded one (newest on a tie), else the newest.
  private var bestBrew: Brew? {
    beanBrews.max {
      ($0.ratingTenths ?? 0, $0.date) < ($1.ratingTenths ?? 0, $1.date)
    }
  }

  /// The screen's one primary action: brew with this bag, starting from what worked.
  private var brewBar: some View {
    Group {
      if let best = bestBrew {
        NavigationLink(value: DeepLink.brewAgain(best.id)) { brewLabel }
      } else {
        NavigationLink {
          BrewFormView(seed: nil, startingBean: bean)
        } label: {
          brewLabel
        }
      }
    }
    .buttonStyle(SteelButtonStyle())
    .accessibilityHint(
      bestBrew == nil ? "Opens a new brew with this bean" : "Starts from its best brew"
    )
    .accessibilityIdentifier("bean.brew")
    .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
    .background(DS.bg, ignoresSafeAreaEdges: .bottom)
    .overlay(alignment: .top) { Hairline() }
  }

  private var brewLabel: some View {
    Text("Brew this bean".dsTitle).font(DS.Font.din(26, relativeTo: .title2)).tracking(1)
      .dynamicTypeSize(...DS.displayCap)
      .frame(maxWidth: .infinity, minHeight: DS.Size.primary)
  }

  // MARK: Dial-in trend

  /// First and latest grade of this bean's graded brews, oldest first. Needs two.
  private var trend: (first: Int, last: Int, count: Int)? {
    let graded = bean.brewSamples.filter { ($0.ratingTenths ?? 0) > 0 }.sorted {
      $0.date < $1.date
    }
    guard graded.count >= 2, let first = graded.first?.ratingTenths,
      let last = graded.last?.ratingTenths
    else { return nil }
    return (first, last, graded.count)
  }

  private func trendLine(_ trend: (first: Int, last: Int, count: Int)) -> some View {
    let grade = { (h: Int) in Rating.text(h) }
    return VStack(alignment: .leading, spacing: 2) {
      Text("DIAL-IN").font(DS.Font.label).foregroundStyle(DS.ink2)
      Text("Rating \(grade(trend.first)) → \(grade(trend.last)) over \(trend.count) brews")
        .font(DS.Font.mono(.title3, .bold)).foregroundStyle(DS.ink)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("bean.trend")
  }

  // MARK: Sections

  private var header: some View {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      Text(bean.name.dsTitle).font(DS.Font.display).foregroundStyle(DS.ink)
        .accessibilityAddTraits(.isHeader)
      if !bean.subtitle.isEmpty {
        Text(bean.subtitle).font(.callout).foregroundStyle(DS.ink2)
      }
      HStack(spacing: DS.Space.sm) {
        Menu {
          Picker("Status", selection: statusBinding) {
            ForEach(BeanStatus.allCases, id: \.self) { Text($0.title).tag($0) }
          }
        } label: {
          HStack(spacing: DS.Space.xs) {
            Text("Status: \(bean.status.title)").font(.subheadline.weight(.semibold))
            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.bold))
              .accessibilityHidden(true)
          }
          .foregroundStyle(DS.ink)
          .padding(.horizontal, DS.Space.md)
          .frame(minHeight: DS.Size.minTap)
          .overlay(Rectangle().strokeBorder(DS.line, lineWidth: DS.rule))
        }
        .accessibilityLabel("Status")
        .accessibilityValue(bean.status.title)
        .accessibilityIdentifier("bean.status")
        if bean.isDecaf { Tag(text: "Decaf") }
      }
    }
  }

  /// The bag photo the bean was added from, kept for reference.
  private func bagPhoto(_ image: UIImage) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      Text("THE BAG").font(DS.Font.label).foregroundStyle(DS.ink)
      Image(uiImage: image).resizable().scaledToFit()
        .overlay(Rectangle().strokeBorder(DS.line, lineWidth: DS.rule))
        .frame(maxWidth: .infinity, maxHeight: 320)
        .accessibilityLabel("Photo of the bag")
        .accessibilityIdentifier("bean.photo")
    }
  }

  private var statusBinding: Binding<BeanStatus> {
    Binding(
      get: { bean.status },
      set: { status in
        if case .failure(let failure) = service.setStatus(bean, status) { error = failure.message }
      })
  }

  private var readouts: some View {
    let layout =
      dts.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.md))
      : AnyLayout(HStackLayout(alignment: .top, spacing: DS.Space.md))
    return VStack(alignment: .leading, spacing: DS.Space.md) {
      layout {
        PaperBox {
          SpecCell(label: "Freshness", value: bean.freshness().title)
        }
        .accessibilityIdentifier("bean.freshness")
        PaperBox {
          SpecCell(label: "Since roast", value: ageText)
        }
      }
      PaperBox {
        VStack(alignment: .leading, spacing: 0) {
          SpecCell(label: "Left in the bag", value: remainingText)
            .accessibilityIdentifier("bean.remaining")
          if let estimate = BeanText.cupsLeft(bean) {
            Text(
              "\(estimate.label) at your usual \(RecipeFormat.weight(estimate.doseG, units)) from this bag."
            )
            .font(.footnote).foregroundStyle(DS.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .bottom], DS.Space.md)
            .accessibilityIdentifier("bean.cupsLeft")
          }
          Hairline()
          Button {
            correctionText =
              bean.remainingG.map {
                RecipeFormat.weight($0, units, withSymbol: false)
              } ?? ""
            correcting = true
          } label: {
            Text("CORRECT THE AMOUNT").font(DS.Font.label).foregroundStyle(DS.ink)
              .frame(maxWidth: .infinity, minHeight: DS.Size.minTap, alignment: .leading)
              .padding(.horizontal, DS.Space.md)
          }
          .disabled(bean.bagWeightG == nil)
          .accessibilityIdentifier("bean.correct")
        }
      }
      if bean.bagWeightG == nil {
        Text("Add the bag weight (Edit) to track how much is left.")
          .font(.footnote).foregroundStyle(DS.ink2)
      } else if bean.stockLevel == .low || bean.stockLevel == .empty {
        Text(bean.stockLevel == .empty ? "This bag is empty." : "This bag is running low.")
          .font(.footnote.weight(.semibold)).foregroundStyle(DS.error)
      }
    }
  }

  /// X6: a bag in the freezer stops aging. One freezer stay is kept per bag.
  private var freezer: some View {
    let stayedOnce = bean.frozenOn != nil && bean.thawedOn != nil
    return VStack(alignment: .leading, spacing: DS.Space.xs) {
      PaperBox {
        VStack(alignment: .leading, spacing: 0) {
          SpecCell(label: "Freezer", value: freezerText)
            .accessibilityIdentifier("bean.freezer")
          Hairline()
          Button {
            toggleFreezer()
          } label: {
            Text((bean.isFrozen ? "TAKE OUT OF THE FREEZER" : "PUT IN THE FREEZER"))
              .font(DS.Font.label).foregroundStyle(DS.ink)
              .frame(maxWidth: .infinity, minHeight: DS.Size.minTap, alignment: .leading)
              .padding(.horizontal, DS.Space.md)
          }
          .disabled(stayedOnce)
          .accessibilityIdentifier("bean.freezer.toggle")
        }
      }
      Text(
        stayedOnce
          ? "This bag has had its freezer stay. Frozen days were left out of its age."
          : "Days in the freezer do not count toward the bag's age."
      )
      .font(.footnote).foregroundStyle(DS.ink2)
    }
  }

  private var freezerText: String {
    guard let frozenOn = bean.frozenOn else { return "Not frozen" }
    let day = Date.FormatStyle().month(.abbreviated).day()
    let start = frozenOn.formatted(day)
    guard let thawedOn = bean.thawedOn else { return "Since \(start)" }
    return "\(start) to \(thawedOn.formatted(day))"
  }

  /// Accept and Dismiss change the bean; a failed save is undone and shown, not hidden.
  private func saveSuggestionAnswer() {
    if case .failure(.saveFailed(let message)) = Store(context: context).save() {
      context.rollback()
      error = message
    }
  }

  private func toggleFreezer() {
    let result = bean.isFrozen ? service.thaw(bean) : service.freeze(bean)
    if case .failure(let failure) = result { error = failure.message }
  }

  private var ageText: String {
    guard let age = bean.ageDays() else { return "—" }
    return age == 1 ? "1 day" : "\(age) days"
  }

  private var remainingText: String {
    guard let left = bean.remainingG, let bag = bean.bagWeightG else { return "—" }
    return "\(RecipeFormat.weight(left, units)) of \(RecipeFormat.weight(bag, units))"
  }

  private var attributes: some View {
    let rows: [(String, String?)] = [
      ("Country", bean.originCountry), ("Region", bean.region), ("Farm", bean.farm),
      ("Process", bean.process), ("Varietal", bean.varietal),
      ("Roast", bean.roastLevel?.title),
      ("Roasted on", bean.roastDate?.formatted(date: .abbreviated, time: .omitted)),
    ]
    let present = rows.compactMap { label, value in value.map { (label, $0) } }
    return Group {
      if !present.isEmpty {
        PaperBox {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(present.enumerated()), id: \.offset) { index, row in
              if index > 0 { Hairline() }
              SpecCell(label: row.0, value: row.1)
            }
          }
        }
      }
    }
  }

  /// Apple AI's guesses, kept apart from the bag's own details until the user accepts them.
  private var aiSuggestion: some View {
    PaperBox {
      VStack(alignment: .leading, spacing: DS.Space.sm) {
        Text("FROM APPLE AI, NOT ON THE BAG").font(DS.Font.label).foregroundStyle(DS.ink2)
          .accessibilityAddTraits(.isHeader)
        ForEach(BeanDetailsAI.pending(for: bean), id: \.label) { row in
          SpecCell(label: row.label, value: row.value)
        }
        Text("Apple AI suggests these from what it knows of this coffee. Check them first.")
          .font(.footnote).foregroundStyle(DS.ink2)
        HStack(spacing: DS.Space.sm) {
          Button("Accept") {
            BeanDetailsAI.accept(bean)
            saveSuggestionAnswer()
          }
          .buttonStyle(SteelButtonStyle())
          .accessibilityIdentifier("bean.aiSuggestion.accept")
          Button("Dismiss") {
            BeanDetailsAI.dismiss(bean)
            saveSuggestionAnswer()
          }
          .frame(minHeight: DS.Size.control)
          .accessibilityIdentifier("bean.aiSuggestion.dismiss")
        }
      }
    }
    .accessibilityIdentifier("bean.aiSuggestion")
  }

  private var flavor: some View {
    KraftNote {
      VStack(alignment: .leading, spacing: DS.Space.xs) {
        Text("FLAVOR NOTES ON THE BAG").font(DS.Font.label).foregroundStyle(DS.ink)
        Text(bean.bagFlavorNotes.joined(separator: ", ")).font(DS.Font.note)
          .foregroundStyle(DS.ink)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var brews: some View {
    let uses = (bean.brewUses ?? []).compactMap { use in
      use.brew.map { (brew: $0, grams: use.grams) }
    }
    // The best rated first, under the Best so far card; newest first on a tie or unrated.
    .sorted {
      ($0.brew.ratingTenths ?? 0, $0.brew.date) > ($1.brew.ratingTenths ?? 0, $1.brew.date)
    }
    return VStack(alignment: .leading, spacing: DS.Space.sm) {
      Text("BREWS WITH THIS BEAN").font(DS.Font.label).foregroundStyle(DS.ink2)
        .accessibilityAddTraits(.isHeader)
      if uses.isEmpty {
        Text("No brew has used this bean yet.").font(.callout).foregroundStyle(DS.ink2)
          .accessibilityIdentifier("bean.brews.empty")
      } else {
        PaperBox {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(uses.enumerated()), id: \.element.brew.id) { index, use in
              if index > 0 { Hairline() }
              NavigationLink(value: DeepLink.brew(use.brew.id)) {
                BrewUseRow(brew: use.brew, grams: use.grams, units: units)
              }
              .buttonStyle(PressableStyle())
              .accessibilityIdentifier("bean.brew.\(use.brew.id.uuidString)")
            }
          }
        }
      }
    }
  }

  // MARK: Actions

  private func applyCorrection() {
    let text = correctionText.replacingOccurrences(of: ",", with: ".")
      .trimmingCharacters(in: .whitespaces)
    guard let value = Double(text) else {
      error = "The amount is not a number."
      return
    }
    switch service.setRemaining(bean, grams: units.grams(fromDisplayWeight: value)) {
    case .success: error = nil
    case .failure(let failure): error = failure.message
    }
  }
}

private struct BrewUseRow: View {
  let brew: Brew
  let grams: Double
  let units: UnitPreferences

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
      VStack(alignment: .leading, spacing: 2) {
        Text((brew.method?.name ?? "Brew").dsTitle).font(DS.Font.headline)
          .foregroundStyle(DS.ink)
        Text(brew.date.formatted(date: .abbreviated, time: .shortened))
          .font(.footnote).foregroundStyle(DS.ink2)
        Text("Used \(RecipeFormat.weight(grams, units))").font(DS.Font.mono(.footnote))
          .foregroundStyle(DS.ink2)
      }
      Spacer(minLength: DS.Space.sm)
      if let grade = brew.ratingTenths, grade > 0 { GradeBadge(tenths: grade) }
    }
    .padding(DS.Space.md)
    .frame(maxWidth: .infinity, minHeight: DS.Size.minTap, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}
