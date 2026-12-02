import SwiftUI

/// The insert or add-on fitted to one brewer: its name, a product link, whether it is in today,
/// and what the brewer holds and how fast it drains with it. Every change is saved as it is made.
struct BrewerAddOnView: View {
  let methodKey: String
  let methodName: String
  /// Shown as a sheet (from Start brew), so it needs its own way out.
  var inSheet = false

  @State private var addOn: BrewerAddOn
  @State private var held: String
  @State private var drain: String
  @State private var testing = false
  @State private var removed: BrewerAddOn?
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  init(methodKey: String, methodName: String, inSheet: Bool = false) {
    self.methodKey = methodKey
    self.methodName = methodName
    self.inSheet = inSheet
    let saved = BrewerAddOn.saved(for: methodKey) ?? BrewerAddOn()
    _addOn = State(initialValue: saved)
    _held = State(initialValue: saved.heldG.map(BrewerFit.grams) ?? "")
    _drain = State(initialValue: saved.drainS.map(String.init) ?? "")
  }

  private var kind: BrewerCapacity.Kind? { BrewerCapacity.methods[methodKey]?.kind }
  private var drains: Bool { kind != .immersion }

  /// The brewer without the add-on: the size picked, or the common one.
  private var stock: BrewerSize? {
    BrewerCapacity.chosen(for: methodKey) ?? BrewerCapacity.defaultSize(for: methodKey)
  }

  /// What a full brewer is when a drain time is typed rather than timed.
  private var fullG: Double? {
    addOn.heldG ?? (kind == .pourThrough ? stock?.pourG : stock?.heldG)
  }

  var body: some View {
    Form {
      Section {
        TextField("Name, such as Copper filter", text: $addOn.name)
          .textInputAutocapitalization(.sentences)
          .submitLabel(.done)
          .focused($focused)
          .accessibilityIdentifier("brewerAddOn.name")
        TextField("Product link (optional)", text: $addOn.link)
          .keyboardType(.URL).textContentType(.URL)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
          .submitLabel(.done)
          .focused($focused)
          .accessibilityIdentifier("brewerAddOn.link")
        if let url = addOn.url {
          Link(destination: url) {
            Label("Open product page", systemImage: "safari")
              .frame(minHeight: DS.Size.control)
          }
          .accessibilityIdentifier("brewerAddOn.open")
        }
        Toggle("Fitted right now", isOn: $addOn.isOn)
          .frame(minHeight: DS.Size.control)
          .accessibilityIdentifier("brewerAddOn.isOn")
      } header: {
        Text("What is fitted to your \(methodName.lowercased())?")
      } footer: {
        Text("Turn it off on days you take it out. Its numbers are kept for next time.")
      }
      .listRowBackground(DS.paper)

      Section {
        if drains {
          Button {
            focused = false
            testing = true
          } label: {
            Label("Test pour", systemImage: "drop")
              .font(DS.Font.headline)
              .frame(maxWidth: .infinity, minHeight: DS.Size.control, alignment: .leading)
          }
          .accessibilityIdentifier("brewerAddOn.testPour")
        }
        LabeledContent("Holds") {
          HStack(spacing: DS.Space.xs) {
            TextField(
              stock.map { BrewerFit.grams(kind == .pourThrough ? $0.pourG : $0.heldG) } ?? "",
              text: heldField
            )
            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            .focused($focused)
            .accessibilityIdentifier("brewerAddOn.held")
            Text("g").foregroundStyle(DS.ink2)
          }
        }
        .frame(minHeight: DS.Size.control)
        if drains {
          LabeledContent("Full, it drains in") {
            HStack(spacing: DS.Space.xs) {
              TextField("not timed", text: drainField)
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                .focused($focused)
                .accessibilityIdentifier("brewerAddOn.drain")
              Text("s").foregroundStyle(DS.ink2)
            }
          }
          .frame(minHeight: DS.Size.control)
        }
      } header: {
        Text("Measured with it fitted")
      } footer: {
        Text(measuredFooter)
      }
      .listRowBackground(DS.paper)

      if !addOn.isEmpty || removed != nil {
        Section {
          if let removed {
            Button("Undo remove") {
              show(removed)
              self.removed = nil
              Feedback.selection()
            }
            .frame(minHeight: DS.Size.control)
            .accessibilityIdentifier("brewerAddOn.undo")
          } else {
            Button("Remove", role: .destructive) {
              removed = addOn
              show(BrewerAddOn())
              Feedback.selection()
            }
            .frame(minHeight: DS.Size.control)
            .accessibilityIdentifier("brewerAddOn.remove")
          }
        }
        .listRowBackground(DS.paper)
      }
    }
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
    .background(DS.bg)
    .navigationTitle("Insert or add-on")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if inSheet {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("brewerAddOn.done")
        }
      }
      ToolbarItemGroup(placement: .keyboard) {
        Spacer()
        Button("Done") { focused = false }
      }
    }
    .onChange(of: addOn) { _, new in
      BrewerAddOn.save(new.isEmpty ? nil : new, for: methodKey)
    }
    .sheet(isPresented: $testing) {
      if let stock, let kind {
        TestPourView(kind: kind, stock: stock, measuredHeldG: addOn.heldG) { result in
          if let heldG = result.heldG { addOn.heldG = heldG }
          addOn.drainedG = result.drainedG
          addOn.drainS = result.drainS
          held = addOn.heldG.map(BrewerFit.grams) ?? ""
          drain = String(result.drainS)
          Feedback.success()
        }
      }
    }
    .accessibilityIdentifier("brewerAddOn.form")
  }

  private var measuredFooter: String {
    var text =
      "Every brew is changed to fit what it holds"
      + (drains ? ", and finishes later when it drains slower. " : ". ")
    if drains, let line = addOn.drainLine {
      text += "Timed: \(line). "
    }
    if let stock {
      text += "Without it: \(BrewerSizeQuestion.holds(stock, methodKey: methodKey).lowercased())."
    }
    return text
  }

  private func show(_ value: BrewerAddOn) {
    addOn = value
    held = value.heldG.map(BrewerFit.grams) ?? ""
    drain = value.drainS.map(String.init) ?? ""
  }

  /// Typed grams; anything that is not a sensible amount of water clears the measurement.
  private var heldField: Binding<String> {
    Binding(
      get: { held },
      set: { text in
        held = text
        let grams = Double(text.replacingOccurrences(of: ",", with: "."))
        addOn.heldG = grams.flatMap { (20...5_000).contains($0) ? $0 : nil }
      })
  }

  /// Typed seconds for a full brewer.
  private var drainField: Binding<String> {
    Binding(
      get: { drain },
      set: { text in
        drain = text
        let seconds = Int(text).flatMap { (1...3_600).contains($0) ? $0 : nil }
        addOn.drainS = seconds
        addOn.drainedG = seconds == nil ? nil : fullG
      })
  }

  /// "Copper filter", "Copper filter, taken out" or "None", for the row that opens this page.
  static func summary(for methodKey: String) -> String {
    guard let addOn = BrewerAddOn.saved(for: methodKey) else { return "None" }
    return addOn.isOn
      ? addOn.shownName.capitalizedFirst : "\(addOn.shownName.capitalizedFirst), taken out"
  }
}

extension String {
  fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The test pour: fill the brewer and type what the scale reads, then time the drain. Two
/// measurements nobody can look up for a brewer with something fitted to it.
struct TestPourView: View {
  struct Result: Equatable {
    /// Nil on a cone, which drains as it is poured and so is never filled to a reading.
    var heldG: Double?
    var drainedG: Double
    var drainS: Int
  }

  let kind: BrewerCapacity.Kind
  let stock: BrewerSize
  let measuredHeldG: Double?
  let done: (Result) -> Void

  @State private var grams = ""
  @State private var timing = false
  @State private var startedAt: Date?
  @State private var stoppedAfter: TimeInterval?
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  private var holds: Bool { kind == .switchable }

  private var amountG: Double? {
    Double(grams.replacingOccurrences(of: ",", with: ".")).flatMap {
      (20...5_000).contains($0) ? $0 : nil
    }
  }

  private var fillSteps: [String] {
    holds
      ? [
        "Fit the add-on and a paper filter, then rinse the filter so the paper is wet.",
        "Close the valve, put the brewer on your scale and zero the scale.",
        "Pour in water until it is as full as you would ever brew, then type what the scale reads.",
      ]
      : [
        "Fit the add-on and a paper filter, then rinse the filter so the paper is wet.",
        "Put the brewer on your mug or carafe.",
        "Measure out the most water you would pour in one go, and type how much that is.",
      ]
  }

  private var drainStep: String {
    holds
      ? "Put the brewer on your mug or carafe. Tap Start as you open the valve, and Stop when "
        + "the stream turns to drips."
      : "Pour all of it in at once. Tap Start as you finish pouring, and Stop when the stream "
        + "turns to drips."
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: DS.Space.lg) {
          VStack(alignment: .leading, spacing: DS.Space.md) {
            Kicker("1. Fill it", color: DS.ink2).accessibilityAddTraits(.isHeader)
            ForEach(Array(fillSteps.enumerated()), id: \.offset) { index, step in
              Text("\(index + 1). \(step)").font(.body).foregroundStyle(DS.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: DS.Space.sm) {
              TextField(holds ? "Scale reading" : "Water", text: $grams)
                .keyboardType(.decimalPad)
                .font(DS.Font.headline)
                .focused($focused)
                .accessibilityIdentifier("testPour.grams")
              Text("g").foregroundStyle(DS.ink2)
            }
            .padding(.horizontal, DS.Space.md)
            .frame(minHeight: DS.Size.control)
            .panel(DS.bg)
          }
          .padding(DS.Space.md)
          .panel(DS.paper)

          VStack(alignment: .leading, spacing: DS.Space.md) {
            Kicker("2. Time the drain", color: DS.ink2).accessibilityAddTraits(.isHeader)
            Text(drainStep).font(.body).foregroundStyle(DS.ink)
              .frame(maxWidth: .infinity, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
              Text(clock(at: context.date))
                .font(DS.Font.din(56, relativeTo: .largeTitle)).monospacedDigit()
                .foregroundStyle(DS.ink)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Drain time")
                .accessibilityValue("\(Int(elapsed(at: context.date).rounded())) seconds")
                .accessibilityIdentifier("testPour.clock")
            }
            SteelButton(
              title: timing ? "Stop" : stoppedAfter == nil ? "Start" : "Time it again",
              kind: timing || stoppedAfter == nil ? .primary : .secondary
            ) {
              focused = false
              if timing {
                stoppedAfter = startedAt.map { Date.now.timeIntervalSince($0) }
                timing = false
                Feedback.success()
              } else {
                startedAt = .now
                stoppedAfter = nil
                timing = true
                Feedback.lift()
              }
            }
            .disabled(amountG == nil)
            .accessibilityIdentifier("testPour.startStop")
            if amountG == nil {
              Text("Type the grams above first.").font(.footnote).foregroundStyle(DS.ink2)
            }
          }
          .padding(DS.Space.md)
          .panel(DS.paper)

          if let result {
            SteelButton(title: "Use these numbers") {
              done(result)
              dismiss()
            }
            .accessibilityIdentifier("testPour.use")
            Text(
              "\(BrewerFit.grams(result.drainedG)) g drained in \(result.drainS) s. Brews on this "
                + "brewer will be fitted and timed to match."
            )
            .font(.footnote).foregroundStyle(DS.ink2)
          }
        }
        .padding(DS.Space.lg)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(DS.bg)
      .navigationTitle("Test pour")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.accessibilityIdentifier("testPour.cancel")
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") { focused = false }
        }
      }
      .onAppear {
        if grams.isEmpty, !holds { grams = BrewerFit.grams(measuredHeldG ?? stock.pourG) }
      }
    }
    .interactiveDismissDisabled(timing)
    .accessibilityIdentifier("testPour.sheet")
  }

  /// Ready once the grams are typed and a drain of at least a second was timed.
  private var result: Result? {
    guard !timing, let amountG, let stoppedAfter, stoppedAfter >= 1 else { return nil }
    return Result(
      heldG: holds ? amountG : nil, drainedG: amountG, drainS: Int(stoppedAfter.rounded()))
  }

  private func elapsed(at date: Date) -> TimeInterval {
    if let stoppedAfter { return stoppedAfter }
    guard timing, let startedAt else { return 0 }
    return max(0, date.timeIntervalSince(startedAt))
  }

  private func clock(at date: Date) -> String {
    let seconds = elapsed(at: date)
    return String(
      format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
  }
}
