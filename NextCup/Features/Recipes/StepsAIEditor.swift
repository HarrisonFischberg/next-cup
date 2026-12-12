import NextCupKit
import SwiftUI

/// The Brew steps card on Start brew with "Fix it with AI": say what is off with the steps
/// ("the steep is too short") and the AI changes only that. Nothing is saved until the new
/// steps are accepted; `accept` gets the whole revised recipe.
struct StepsAIEditor: View {
  /// The recipe as it is about to be brewed: scaled, tuned and fitted to the brewer.
  let draft: RecipeDraft
  let method: BrewMethod?
  let grinderName: String?
  let units: UnitPreferences
  let onEdit: () -> Void
  let accept: (RecipeReviewAI.Review) -> Void

  /// What the user typed; kept when the sheet closes, so a half-written note is not lost.
  @State private var text = ""
  @State private var working = false
  @State private var job: Task<Void, Never>?
  /// The request whose answer is still wanted; a closed sheet wants none.
  @State private var asked: UUID?
  @State private var review: RecipeReviewAI.Review?
  @State private var error: String?
  @State private var composing = false
  @State private var disclosure: AIProvider?
  @State private var sizeQuestion: BrewMethod?
  @FocusState private var typing: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let ideas = [
    "The steep is too short", "Too much time at the end", "Bloom longer", "Fewer pours",
  ]

  private var changes: [StepChange]? {
    review.map { StepsDiff.changes(from: draft.steps, to: $0.draft.steps) }
  }

  private var canSend: Bool {
    RecipeReviewAI.canRevise && !working
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    let rows = draft.steps.enumerated().map { BrewStepRow(index: $0, step: $1) }
    let totalS = max(draft.totalTimeS ?? 0, (rows.last?.startS ?? 0) + 30)
    BrewStepsCard(
      rows: rows, totalS: totalS, units: units, onEdit: onEdit, banner: AnyView(entry)
    )
    // A new dose or brewer size makes new steps; an answer about the old ones is stale.
    .onChange(of: StepsDiff.key(draft)) { review = nil }
    .sheet(isPresented: $composing) {
      gates(sheet).onDisappear {
        if !composing { close() }
      }
    }
  }

  // MARK: On the card

  /// A full-width white button over the steps.
  private var entry: some View {
    Button(action: open) {
      HStack(spacing: DS.Space.sm) {
        AISpark()
        Text("Something off? Fix it with AI").foregroundStyle(DS.onSignal)
      }
      .font(.body.weight(.semibold))
      .frame(maxWidth: .infinity, minHeight: DS.Size.control)
      .background(DS.signal, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(PressableStyle())
    .accessibilityHint("Say what is off with these steps and the AI changes only that")
    .accessibilityIdentifier("recipe.steps.ai")
  }

  // MARK: The note

  private func composer(field: Color) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.md) {
      TextField("What's off? For example: the steep is too short", text: $text, axis: .vertical)
        .lineLimit(2...5).focused($typing)
        .padding(DS.Space.md)
        .background(field, in: RoundedRectangle(cornerRadius: DS.radius * 0.7, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: DS.radius * 0.7, style: .continuous)
            .strokeBorder(DS.line.opacity(0.6), lineWidth: 1)
        )
        .accessibilityLabel("What is off with the steps")
        .accessibilityIdentifier("recipe.revise.note")
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: DS.Space.sm) {
          ForEach(Self.ideas, id: \.self) { idea in
            Button(idea) {
              let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
              text = typed.isEmpty ? idea : "\(typed). \(idea)"
              Feedback.selection()
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(DS.ink)
            .padding(.horizontal, DS.Space.md).frame(minHeight: 36)
            .overlay(Capsule().strokeBorder(DS.line, lineWidth: 1))
            .contentShape(Capsule())
          }
        }
        .padding(.vertical, (DS.Size.minTap - 36) / 2)
      }
      .accessibilityLabel("Common problems")
      if let error {
        Text(error).font(.footnote).foregroundStyle(DS.error)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("recipe.revise.error")
      }
      SteelButton(title: "Revise steps", isLoading: working, action: request)
        .disabled(!canSend)
        .accessibilityIdentifier("recipe.revise.go")
      Text(footnote).font(.footnote).foregroundStyle(DS.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Who reads the recipe: the keyed provider (only on the tap) or Apple's model on the iPhone.
  private var footnote: String {
    guard RecipeReviewAI.canRevise else {
      return "Turn on Apple Intelligence, or add a key in Settings > AI, to use this."
    }
    let who =
      (DirectAI.pendingDisclosure?.title ?? RecipeReviewAI.cloudProviderTitle).map { name in
        "Sends the brewer, \(grinderName.map { "your \($0), " } ?? "")these numbers, the steps "
          + "and your note to \(name). "
      } ?? "Apple Intelligence reads the recipe on this iPhone. "
    return who + "Everything you did not mention stays as it is."
  }

  // MARK: The sheet

  private var sheet: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: DS.Space.lg) {
          if let review, let changes {
            result(review, changes)
          } else {
            Text(
              "Tell the AI what is off with these steps. It changes only that and keeps the rest."
            )
            .font(.body).foregroundStyle(DS.ink)
            .fixedSize(horizontal: false, vertical: true)
            composer(field: DS.paper)
          }
        }
        .padding(DS.Space.lg)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(DS.bg)
      .navigationTitle(review == nil ? "Fix with AI" : "Revised steps")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(review == nil ? "Cancel" : "Keep mine") {
            review == nil ? close() : discard(closing: true)
          }
          .accessibilityIdentifier("recipe.revise.keep")
        }
        if review != nil {
          ToolbarItem(placement: .primaryAction) {
            Button("Try again") { discard() }.accessibilityIdentifier("recipe.revise.again")
          }
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") { typing = false }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let review {
          SteelButton(title: "Use these steps") { use(review) }
            .accessibilityIdentifier("recipe.revise.use")
            .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
            .background(DS.bg, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) { Hairline().opacity(0.5) }
        }
      }
    }
    .presentationDetents(review == nil ? [.medium, .large] : [.large])
    .accessibilityIdentifier("recipe.revise")
  }

  @ViewBuilder private func result(_ review: RecipeReviewAI.Review, _ changes: [StepChange])
    -> some View
  {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      SectionRule("What changed")
      ReviewChangesList(changes: review.changes)
      if review.changes.isEmpty, !review.summary.isEmpty {
        Text(review.summary).font(.body).foregroundStyle(DS.ink)
          .fixedSize(horizontal: false, vertical: true)
      }
      ForEach(figures(review), id: \.self) {
        Text($0).font(DS.Font.mono(.footnote, .semibold)).foregroundStyle(DS.ink)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("recipe.revise.result")
    VStack(alignment: .leading, spacing: DS.Space.md) {
      SectionRule("Before and after")
      StepChangeColumns(changes: changes, units: units)
    }
    Text("Suggested by \(review.source). Everything not marked is as it was.")
      .font(.footnote).foregroundStyle(DS.ink2)
  }

  private func figures(_ review: RecipeReviewAI.Review) -> [String] {
    StepsDiff.figures(from: draft, to: review.draft, units: units)
  }

  /// The keyed provider's notice and the brewer size question, asked from whatever is in front.
  private func gates(_ content: some View) -> some View {
    content
      .sheet(item: $disclosure) { provider in
        AIDisclosureView(provider: provider) {
          AIPreferences().acceptDisclosure(for: provider)
          disclosure = nil
          request()
        } cancel: {
          disclosure = nil
        }
      }
      .sheet(item: $sizeQuestion) { method in
        BrewerSizeQuestion(method: method) {
          sizeQuestion = nil
          request()
        }
      }
  }

  // MARK: Actions

  private func open() {
    Feedback.tap()
    composing = true
  }

  private func close() {
    job?.cancel()
    asked = nil
    working = false
    typing = false
    composing = false
  }

  /// Drops the AI's steps and goes back to the note, which is still there to change.
  private func discard(closing: Bool = false) {
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { review = nil }
    if closing { close() }
  }

  private func use(_ review: RecipeReviewAI.Review) {
    Feedback.success()
    self.review = nil
    text = ""
    close()
    accept(review)
  }

  private func request() {
    typing = false
    error = nil
    let critique = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !critique.isEmpty, !working else { return }
    if let pending = DirectAI.pendingDisclosure {
      disclosure = pending
      return
    }
    if let method, BrewerCapacity.needsAsking(method.builtInKey) {
      sizeQuestion = method
      return
    }
    let base = draft
    let id = UUID()
    asked = id
    working = true
    job = Task {
      defer { if asked == id { working = false } }
      do {
        let answer = try await RecipeReviewAI.revise(
          base, method: method, critique: critique, grinder: grinderName)
        guard !Task.isCancelled, asked == id else { return }
        let same =
          StepsDiff.changes(from: base.steps, to: answer.draft.steps)
          .allSatisfy { $0.status == .same }
          && StepsDiff.figures(from: base, to: answer.draft, units: units).isEmpty
        if same {
          error = "The AI left the steps as they are. Try saying what is off another way."
          Feedback.error()
        } else {
          withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { review = answer }
          Feedback.success()
        }
      } catch {
        guard !Task.isCancelled, asked == id else { return }
        self.error =
          "The AI could not change the steps in a way that adds up. Your steps are unchanged."
        Feedback.error()
      }
    }
  }
}
