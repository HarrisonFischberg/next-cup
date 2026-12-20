import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S06, the Brew tab: a big title, search, the brew methods as drawings (tap one for its
/// styles), More methods for the ones left out in onboarding, then Your recipes as cards.
/// Searching lists matching recipes by brew style.
struct RecipeLibraryView: View {
  @Query(sort: \Recipe.name) private var storedRecipes: [Recipe]
  /// Without the recipe waiting out its Undo.
  private var allRecipes: [Recipe] { storedRecipes.filter { $0.id != pendingDelete } }
  @Query private var beans: [Bean]
  @Query(filter: #Predicate<BrewMethod> { $0.isHidden }) private var hiddenMethods: [BrewMethod]
  @Query(filter: #Predicate<BrewMethod> { !$0.isHidden }, sort: \BrewMethod.sortOrder)
  private var shownMethods: [BrewMethod]
  @State private var search = ""
  @State private var editor: RecipeEditorTarget?
  @State private var creatingWithAI = false
  /// The recipe "Create with AI" wrote, opened in the editor once its sheet is gone.
  @State private var aiDraft: RecipeDraft?
  /// The recipe taken off the page and waiting out its Undo; deleted when the toast runs out.
  @State private var pendingDelete: UUID?
  @State private var deleteTimer: Task<Void, Never>?
  @State private var deleteError: String?
  @State private var scrollPosition = ScrollPosition(edge: .top)
  /// The provider's notice, opened from the automatic Next Cup's banner.
  @State private var notice: AIProvider?
  @Environment(AppRouter.self) private var router: AppRouter?
  @Environment(\.modelContext) private var context
  @Environment(\.dynamicTypeSize) private var dts
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  /// Only the methods picked in onboarding (or under More methods); a recipe with no method stays.
  private var recipes: [Recipe] {
    let hidden = Set(hiddenMethods.map(\.id))
    return allRecipes.filter { !hidden.contains($0.method?.id ?? UUID()) }
  }

  private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private var matches: [Recipe] {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else {
      // A brewed AI pick stays in the Journal unless it was favorited.
      return recipes.filter {
        !$0.isVersion && !$0.isNextCup && !($0.isBrewAdvice && !$0.isFavorite)
      }
    }
    return recipes.filter { recipe in
      [
        recipe.name, recipe.method?.name, recipe.credit, nextCupLabel(recipe),
        RecipeFormat.groupTitle(for: recipe),
      ]
      .contains { $0?.localizedStandardContains(term) == true }
    }
  }

  /// What the AI made from past brews, pinned on top, even for a method left out of the page.
  private var nextCups: [Recipe] {
    allRecipes.filter(\.isNextCup).sorted { $0.updatedAt > $1.updatedAt }
  }

  private func nextCupLabel(_ recipe: Recipe) -> String? {
    guard recipe.isNextCup else { return nil }
    let parts = recipe.nextCupBeans(in: beans)
    guard !parts.isEmpty else { return recipe.creditURL == nil ? "No bag linked" : "Bag removed" }
    return parts.map { part in
      let roaster = beans.first { $0.id == part.beanID }?.roaster?.name
      return part.name + (roaster.map { " · " + $0 } ?? "")
    }.joined(separator: " + ")
  }

  /// Brew-advice picks not rated yet, one group per bean, newest bean first.
  private var toTry: [(title: String, recipes: [Recipe])] {
    let grouped = Dictionary(grouping: allRecipes.filter(\.isToTry), by: \.adviceBeanID)
    return grouped.map { id, recipes in
      let bean = beans.first { $0.id == id }
      return (
        bean.map { "Recipes for the \($0.name)" } ?? "Recipes for your beans",
        recipes.sorted { $0.createdAt < $1.createdAt }, bean?.createdAt ?? .distantPast
      )
    }
    .sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
  }

  private var groups: [(title: String, recipes: [Recipe])] {
    let grouped = Dictionary(grouping: matches, by: RecipeFormat.groupOrder(for:))
    return grouped.keys.sorted().compactMap { key in
      guard let first = grouped[key]?.first, let members = grouped[key] else { return nil }
      return (RecipeFormat.groupTitle(for: first), members)
    }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: DS.Space.xl) {
        PageHeader(title: "Brew") {
          SettingsGear(id: "recipes.settings", large: true)
          Menu {
            Button("Create with AI", systemImage: "sparkles") { creatingWithAI = true }
              .accessibilityIdentifier("recipes.add.ai")
            Button("New recipe", systemImage: "square.and.pencil") { editor = .new }
              .accessibilityIdentifier("recipes.add.blank")
          } label: {
            Image(systemName: "plus").font(.title2.weight(.bold)).foregroundStyle(DS.onSignal)
              .frame(width: 52, height: 52).background(DS.signal, in: Circle())
          }
          .accessibilityLabel("Add recipe")
          .accessibilityIdentifier("recipes.add")
        }
        searchField
        if let deleteError {
          StateBanner(kind: .error, message: deleteError, actionTitle: "Dismiss") {
            self.deleteError = nil
          }
        }
        if searching {
          if matches.isEmpty {
            EmptyState(
              title: "No matches",
              message: "No recipe matches “\(search)”. Try a method or a name.",
              actionTitle: "Clear search", action: { search = "" })
          } else {
            ForEach(groups, id: \.title) { group in section(group.title, group.recipes) }
          }
        } else {
          autoNextCup
          if !nextCups.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.md) {
              SectionRule("Recipes for your Next Cup")
              section("", nextCups)
            }
          }
          ForEach(toTry, id: \.title) { group in
            SectionRule(title: group.title) {
              let count = group.recipes.count
              Text(
                count > BeanBrewAI.pickCount
                  ? "\(count) saved" : "\(count) of \(BeanBrewAI.pickCount) saved"
              )
              .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(DS.accent)
              .accessibilityIdentifier("recipes.toTry.count")
            }
            section("", group.recipes)
          }
          methods
          if nextCups.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
              SectionRule("Recipes for your Next Cup")
              Text("Rate a brew to get a recipe tailored to your taste.")
                .font(.subheadline).foregroundStyle(DS.ink2)
                .accessibilityIdentifier("recipes.nextCup.empty")
            }
          }
          if matches.isEmpty {
            EmptyState(
              title: "Your recipes",
              message: "Choose a method above or create a recipe of your own.",
              actionTitle: "New recipe", action: { editor = .new })
          } else {
            SectionRule("Your recipes")
            ForEach(groups, id: \.title) { group in section(group.title, group.recipes) }
          }
        }
      }
      .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.lg)
    }
    .scrollPosition($scrollPosition)
    .onAppear { NextCupAuto.shared.resume(store: Store(context: context)) }
    .sheet(item: $notice) { provider in
      AIDisclosureView(provider: provider) {
        AIPreferences().acceptDisclosure(for: provider)
        notice = nil
        NextCupAuto.shared.retry(store: Store(context: context))
      } cancel: {
        notice = nil
        NextCupAuto.shared.cancel()
      }
    }
    .onChange(of: router?.brewTopRequests) {
      search = ""
      scrollPosition.scrollTo(edge: .top)
    }
    .background(DS.bg)
    .scrollDismissesKeyboard(.immediately)
    // The page draws its own title and search, so the bar would only be an empty strip.
    .navigationTitle("Brew")
    .toolbar(.hidden, for: .navigationBar)
    .sheet(item: $editor) { target in
      RecipeEditorView(target: target) { _ in editor = nil }
    }
    .sheet(
      isPresented: $creatingWithAI,
      onDismiss: {
        if let aiDraft { editor = .prepared(aiDraft) }
        aiDraft = nil
      }
    ) {
      RecipeCreateAIView { draft in
        aiDraft = draft
        creatingWithAI = false
      } cancel: {
        creatingWithAI = false
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if pendingDelete != nil {
        SteelToast(message: "Recipe deleted", actionTitle: "Undo", action: undoDelete)
          .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.sm)
          .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
          .accessibilityIdentifier("recipes.toast")
      }
    }
    .onDisappear { commitPendingDelete() }
    .accessibilityIdentifier("tab.root.recipes")
  }

  /// How the Next Cup made on save is getting on. Nothing shows once it is on the card.
  @ViewBuilder private var autoNextCup: some View {
    switch NextCupAuto.shared.status {
    case .idle: EmptyView()
    case .working:
      StateBanner(kind: .info, message: "Working out your next cup from your latest brew.")
        .accessibilityIdentifier("recipes.nextCup.working")
    case .failed(let message):
      StateBanner(
        kind: .error, message: "Your Next Cup was not updated. \(message)",
        actionTitle: "Try again"
      ) {
        NextCupAuto.shared.retry(store: Store(context: context))
      }
      .accessibilityIdentifier("recipes.nextCup.failed")
    case .needsNotice(let provider):
      StateBanner(
        kind: .info,
        message: "Saving a brew can write your Next Cup with \(provider.title). See what it sends.",
        actionTitle: "Review"
      ) {
        notice = provider
      }
      .accessibilityIdentifier("recipes.nextCup.notice")
    }
  }

  // MARK: Delete with Undo

  private func delete(_ recipe: Recipe) {
    commitPendingDelete()
    Feedback.lift()
    withAnimation(DS.Motion.exit(reduceMotion)) { pendingDelete = recipe.id }
    deleteTimer = Task {
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled else { return }
      commitPendingDelete()
    }
  }

  private func undoDelete() {
    deleteTimer?.cancel()
    Feedback.tap()
    withAnimation(DS.Motion.exit(reduceMotion)) { pendingDelete = nil }
  }

  /// Removes the recipe that was waiting out its Undo window. A write failure puts it
  /// back and says so, so nothing disappears without being deleted.
  private func commitPendingDelete() {
    deleteTimer?.cancel()
    guard let id = pendingDelete else { return }
    withAnimation(DS.Motion.exit(reduceMotion)) { pendingDelete = nil }
    let store = Store(context: context)
    guard let recipe = try? store.find(Recipe.self, id: id) else { return }
    if case .failure(let failure) = RecipeEditorService(store: store).delete(recipe) {
      Feedback.error()
      deleteError = "The recipe was not deleted. \(failure.message)"
    }
  }

  /// Search, drawn on the page under the title rather than in the bar.
  private var searchField: some View {
    HStack(spacing: DS.Space.sm) {
      Image(systemName: "magnifyingglass").font(.body.weight(.semibold)).foregroundStyle(DS.ink2)
        .accessibilityHidden(true)
      TextField("Search recipes", text: $search).font(.body).foregroundStyle(DS.ink)
        .submitLabel(.search)
        .accessibilityIdentifier("recipes.search")
      if !search.isEmpty {
        Button {
          search = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(DS.ink2)
            .frame(width: DS.Size.minTap, height: DS.Size.minTap)
        }
        .accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, DS.Space.md)
    .frame(minHeight: DS.Size.control)
    .background(DS.ink.opacity(0.06), in: Capsule())
  }

  /// The brewers in use on a colour block, each opening its styles, with the pull-down
  /// for the rest in its corner.
  private var methods: some View {
    VStack(alignment: .leading, spacing: DS.Space.sm) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline) {
          methodHeading
          Spacer(minLength: DS.Space.sm)
          moreMethods
        }
        VStack(alignment: .leading, spacing: 0) {
          methodHeading
          moreMethods
        }
      }
      .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm)
      if shownMethods.isEmpty {
        Text("Select a method to see its recipes here.")
          .font(.subheadline).foregroundStyle(DS.ink2)
          .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.lg)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .top, spacing: DS.Space.lg) {
          ForEach(shownMethods) { method in
            NavigationLink(value: DeepLink.method(method.id)) { methodTile(method) }
              .buttonStyle(PressableStyle())
              .accessibilityIdentifier("brew.method.\(method.name)")
          }
        }
        .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.lg)
      }
    }
    .colorBlock()
  }

  private var methodHeading: some View {
    Text("Explore by method").font(DS.Font.headline).foregroundStyle(DS.ink)
      .accessibilityAddTraits(.isHeader)
  }

  private func methodTile(_ method: BrewMethod) -> some View {
    let count = method.builtInKey == NespressoJokeView.methodKey ? 1 : method.recipes?.count ?? 0
    let side: CGFloat = dts.isAccessibilitySize ? 120 : 76
    return VStack(spacing: DS.Space.xs) {
      BrewGlyphView(glyph: method.glyph).frame(width: side, height: side)
      Text(method.shortName).font(.footnote.weight(.semibold)).foregroundStyle(DS.ink)
        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
      Text(count == 1 ? "1 style" : "\(count) styles").font(.caption).foregroundStyle(DS.ink2)
    }
    .frame(width: dts.isAccessibilitySize ? 132 : 94)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  /// The pull-down for methods left out in onboarding; a sheet keeps the row tidy.
  private var moreMethods: some View {
    NavigationLink {
      ScrollView {
        VStack(alignment: .leading, spacing: DS.Space.lg) {
          Text("Tap a brewer to show or hide it on the Brew page.").font(.subheadline)
            .foregroundStyle(DS.ink2)
          MethodChips()
        }
        .padding(DS.Space.lg)
      }
      .background(DS.bg)
      .navigationTitle("Methods")
      .navigationBarTitleDisplayMode(.inline)
    } label: {
      HStack(spacing: DS.Space.xs) {
        Text(hiddenMethods.isEmpty ? "All methods" : "More methods (\(hiddenMethods.count))")
          .font(.subheadline.weight(.semibold))
        Image(systemName: "chevron.right").font(.caption.weight(.bold))
      }
      .foregroundStyle(DS.accent).frame(minHeight: DS.Size.minTap)
    }
    .accessibilityIdentifier("recipes.moreMethods")
  }

  private func section(_ title: String, _ members: [Recipe]) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.md) {
      if !title.isEmpty { Kicker(title, color: DS.ink2).accessibilityAddTraits(.isHeader) }
      ForEach(members) { recipe in
        NavigationLink(value: DeepLink.recipe(recipe.id)) { card(recipe) }
          .buttonStyle(PressableStyle())
          .contextMenu {
            favoriteButton(recipe)
            if recipe.builtInKey == nil {
              Button("Edit", systemImage: "pencil") { editor = .edit(recipe.id) }
            }
            Button(
              recipe.builtInKey == nil ? "Duplicate" : "Customize",
              systemImage: recipe.builtInKey == nil
                ? "plus.square.on.square" : "slider.horizontal.3"
            ) { editor = .copy(recipe.id) }
            ShareLink(item: recipe.shareText(units)) {
              Label("Share", systemImage: "square.and.arrow.up")
            }
            if recipe.builtInKey == nil {
              Button("Delete", systemImage: "trash", role: .destructive) { delete(recipe) }
                .accessibilityIdentifier("recipe.delete")
            }
          }
          .accessibilityAction(named: recipe.isFavorite ? "Unfavorite" : "Favorite") {
            toggleFavorite(recipe)
          }
          .accessibilityIdentifier("recipe.row.\(recipe.id.uuidString)")
      }
    }
  }

  private func favoriteButton(_ recipe: Recipe) -> some View {
    Button(
      recipe.isFavorite ? "Unfavorite" : "Favorite",
      systemImage: recipe.isFavorite ? "star.slash" : "star"
    ) { toggleFavorite(recipe) }
    .accessibilityIdentifier("recipe.favorite")
  }

  private func toggleFavorite(_ recipe: Recipe) {
    var result: Result<Void, StoreError> = .success(())
    withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) {
      result = Store(context: context).toggleFavorite(recipe, \.isFavorite)
    }
    if case .failure(.saveFailed(let message)) = result {
      Feedback.error()
      deleteError = "The favorite was not saved. \(message)"
    } else {
      Feedback.tap()
    }
  }

  /// A recipe card: its brewer on a colour block, then the name, method and numbers.
  private func card(_ recipe: Recipe) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if heroPhoto(methodKey: recipe.method?.builtInKey, role: .card) != nil {
        HeroBanner(
          methodKey: recipe.method?.builtInKey, role: .card, height: recipe.isNextCup ? 164 : 210)
      } else {
        HStack {
          Spacer(minLength: 0)
          BrewHero(glyph: recipe.method?.glyph ?? .cup, size: 170)
          Spacer(minLength: 0)
        }
        .padding(.vertical, DS.Space.xl)
        .frame(maxWidth: .infinity)
        .background(DS.kraft)
      }
      VStack(alignment: .leading, spacing: DS.Space.xs) {
        HStack(alignment: .firstTextBaseline) {
          Text(recipe.name.dsTitle).font(DS.Font.din(28, relativeTo: .title2))
            .foregroundStyle(DS.ink).lineLimit(2).minimumScaleFactor(0.8)
          Spacer(minLength: DS.Space.sm)
          Image(systemName: "chevron.right").font(.footnote.weight(.bold))
            .foregroundStyle(DS.ink2).accessibilityHidden(true)
        }
        if let label = nextCupLabel(recipe) {
          Text(label).font(.headline).foregroundStyle(DS.signal)
        }
        if let method = recipe.method?.name {
          Text(method).font(.subheadline).foregroundStyle(DS.ink2)
        }
        Hairline().opacity(0.5).padding(.vertical, DS.Space.xs)
        RecipeMeasures(recipe: recipe, units: units)
      }
      .padding(DS.Space.lg)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .topTrailing) {
      if recipe.isFavorite { FavoriteStar().padding(DS.Space.md) }
    }
    .panel(DS.paper)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}
