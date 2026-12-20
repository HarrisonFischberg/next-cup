import NextCupKit
import SwiftData
import SwiftUI
import UIKit

/// S05, the active brew: one screen that walks the schedule by itself. A slim music bar
/// and the step progress sit at the top; the instruction says what to do now, a cup fills
/// as the water goes in beside the countdown to the next step, and the next step waits
/// above Pause. The whole screen turns into the field colour while your hands are needed.
/// Time is always derived from saved dates, so the screen catches up the moment the
/// app returns to the foreground. Past the target the brew keeps running until
/// Finish brew, which records the time actually reached.
struct TimerView: View {
  @State private var session: TimerSession
  @State private var seed: BrewFormSeed?
  /// Set once the brew from this run is saved, so it cannot be logged twice.
  @State private var logged = false
  @State private var confirmsEnd = false
  @State private var editingWeights = false
  @State private var corrected: BrewFormSeed?
  @State private var finishedShown = false
  @State private var laterError: String?
  /// The phone's volume is all the way down while the brew's sound is on.
  @State private var muted = false
  /// Bumped five seconds before each step change, for the get-ready haptic.
  @State private var readyCue = 0
  /// The second the warning chime played in, so that second gets no tick on top of it.
  @State private var chimedSecond: Int?
  /// When the big button was last pressed: a second tap right behind it is a slip of a wet
  /// thumb, not a wish to pause the brew just started or to leave the finish unread.
  @State private var lastPrimaryTap = Date.distantPast
  static let countdownKey = "timer.useCountdown"
  @AppStorage(TimerView.countdownKey) private var useCountdown = false
  @State private var startDeadline: ContinuousClock.Instant?
  @State private var secondsLeft = 3
  @AppStorage(UnitStorage.weightKey) private var weightUnit = WeightUnit.grams.rawValue
  @AppStorage(UnitStorage.temperatureKey) private var temperatureUnit = TemperatureUnit.celsius
    .rawValue
  @AppStorage(SystemTimerHaptics.soundKey) private var sound = true
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.modelContext) private var context
  /// The app's tabs; with them, Rate after this cup lands on the Journal.
  @Environment(AppRouter.self) private var router: AppRouter?
  @Environment(\.dynamicTypeSize) private var dts
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The recipe whose timer is on screen, so reopening that brew from the Live Activity
  /// or Siri keeps this screen.
  @MainActor static var showing: UUID?

  init(setup: TimerSetup) {
    _session = State(initialValue: TimerSession(setup: setup))
  }

  private var units: UnitPreferences {
    UnitPreferences(
      weight: WeightUnit(rawValue: weightUnit) ?? .grams,
      temperature: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius)
  }

  private var state: TimerState { session.state }
  private var setup: TimerSetup { session.setup }
  private var plan: TimerPlan { setup.plan }
  private var groups: [[Int]] { plan.displayGroups }
  private var currentGroup: Int? { state.currentIndex.flatMap { plan.groupIndex(ofStep: $0) } }
  private var running: Bool { state.phase == .running || state.phase == .paused }
  private var motion: Animation? { reduceMotion ? nil : DS.flavor.motion.transition }
  private var textMotion: Animation? { reduceMotion ? nil : DS.flavor.motion.text }

  /// Your hands are needed: pouring, closing a valve, or the last five seconds before a
  /// step. The screen turns into the field colour; the chip and the title say it in words.
  private var hot: Bool { (handsOn || soon) && session.outcome == nil }
  /// Text on whichever ground is showing, and its quieter partner.
  private var fg: Color { hot ? DS.onField : DS.ink }
  private var soft: Color { hot ? DS.fieldSoft : DS.ink2 }

  var body: some View {
    // The music and progress stay put and the rest scrolls under them; at accessibility
    // sizes they would fill the screen, so there everything scrolls together.
    VStack(alignment: .leading, spacing: DS.Space.md) {
      if !dts.isAccessibilitySize { header }
      GeometryReader { room in
        ScrollView {
          VStack(spacing: DS.Space.lg) {
            if dts.isAccessibilitySize { header }
            if !sound, session.outcome == nil { soundPrompt }
            if muted, sound, session.outcome == nil {
              StateBanner(
                kind: .info,
                message: "Your volume is all the way down. Turn it up to hear the ticks and music."
              )
              .accessibilityIdentifier("timer.muted")
            }
            if let laterError {
              StateBanner(kind: .error, message: laterError).accessibilityIdentifier(
                "timer.laterError")
            }
            // The cup sits in the middle of whatever room the words leave.
            if session.outcome != nil {
              Spacer(minLength: 0)
              finishedBanner
              if !logged, let run = finishedSeed {
                Button {
                  editingWeights = true
                } label: {
                  Label("Adjust measurements", systemImage: "slider.horizontal.3")
                    .frame(minHeight: DS.Size.minTap)
                }
                .accessibilityIdentifier("timer.adjust")
                .sheet(isPresented: $editingWeights) {
                  FinishWeights(run: run, units: units, espresso: setup.methodKey == "espresso") {
                    corrected = $0
                  }
                }
                if let corrected {
                  Text(corrected.measurementSummary(units, espresso: setup.methodKey == "espresso"))
                    .font(.subheadline).foregroundStyle(DS.ink2)
                    .multilineTextAlignment(.center)
                }
              }
              Spacer(minLength: 0)
            } else {
              instruction
              Spacer(minLength: 0)
              dial
              Spacer(minLength: 0)
            }
            // At accessibility sizes the controls would fill the screen, so they scroll too.
            if dts.isAccessibilitySize { controls }
          }
          .padding(.vertical, DS.Space.sm)
          .frame(maxWidth: .infinity, minHeight: room.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
    }
    .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.lg)
    // A container, so the screen's identifier does not replace its children's.
    .accessibilityElement(children: .contain)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !dts.isAccessibilitySize {
        controls.padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md)
          // Its own ground, so nothing scrolls through the buttons.
          .background(hot ? DS.field : DS.bg, ignoresSafeAreaEdges: .bottom)
      }
    }
    // The field starts under the bar with the Start brew poster's corners, so the status
    // bar and the bar's buttons keep their own colours.
    .background {
      UnevenRoundedRectangle(topLeadingRadius: 36, topTrailingRadius: 36, style: .continuous)
        .fill(hot ? DS.field : DS.bg).ignoresSafeArea(edges: .bottom)
    }
    .background(DS.bg)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hot)
    .navigationTitle("Brew")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      if state.phase == .notStarted {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            useCountdown.toggle()
          } label: {
            Label("3s", systemImage: useCountdown ? "3.circle.fill" : "3.circle")
          }
          .accessibilityLabel("Three-second countdown")
          .accessibilityValue(useCountdown ? "On" : "Off")
          .accessibilityIdentifier("timer.delay")
          .disabled(startDeadline != nil)
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          sound.toggle()
        } label: {
          Label(
            sound ? "Sound on" : "Sound off",
            systemImage: sound ? "speaker.wave.2.fill" : "speaker.slash.fill")
        }
        .accessibilityHint("Plays a soft tick, a chime at each step, and music")
        .accessibilityIdentifier("timer.sound")
      }
    }
    .navigationDestination(item: $seed) { seed in
      BrewFormView(seed: seed, onSaved: { logged = true })
    }
    .confirmationDialog(
      "End this brew early?", isPresented: $confirmsEnd, titleVisibility: .visible
    ) {
      Button("End and log it", role: .destructive) { session.endEarly() }
      Button("Keep brewing", role: .cancel) {}
    } message: {
      Text("The time reached so far is kept and goes into the journal entry.")
    }
    .background { Color.clear.accessibilityElement().accessibilityIdentifier("timer.screen") }
    .task(id: startDeadline) {
      guard let deadline = startDeadline else { return }
      for remaining in (1...3).reversed() {
        secondsLeft = remaining
        do {
          try await Task.sleep(until: deadline - .seconds(remaining - 1), clock: .continuous)
        } catch { return }
      }
      guard startDeadline == deadline, !Task.isCancelled, scenePhase == .active else { return }
      startDeadline = nil
      lastPrimaryTap = Date()
      session.start()
    }
    .task {
      while !Task.isCancelled {
        session.tick()
        muted = BrewAudio.isMuted
        try? await Task.sleep(for: .seconds(session.nextTickDelay()), tolerance: .milliseconds(5))
      }
    }
    // Coming back catches up without replaying the cues that were missed, and picks the
    // music back up if the system stopped it while the app was closed.
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else {
        startDeadline = nil
        return
      }
      session.tick(cues: false)
      if state.phase == .running { BrewAudio.shared.resume() }
    }
    .onChange(of: currentGroup) { _, group in announce(group: group) }
    .onChange(of: state.targetReached) { _, reached in
      if reached, running { AccessibilityNotification.Announcement.urgent("Target time reached") }
    }
    // Five seconds out: a chime, a tap and a spoken heads-up, so no step arrives unannounced.
    .onChange(of: soon) { _, now in
      guard now, scenePhase == .active else { return }
      readyCue += 1
      chimedSecond = Int(state.elapsedS)
      BrewAudio.shared.chime()
      AccessibilityNotification.Announcement.urgent("Get ready: \(upcoming.action)")
    }
    .sensoryFeedback(.warning, trigger: readyCue)
    // A tick each running second; the music follows the brew: playing, paused, over.
    .onChange(of: Int(state.elapsedS)) { _, _ in
      guard state.phase == .running else { return }
      if chimedSecond != Int(state.elapsedS) { BrewAudio.shared.tick() }
      if scenePhase == .active { BrewAudio.shared.resume() }
    }
    .onChange(of: state.phase, initial: true) { _, phase in
      switch phase {
      case .running: BrewAudio.shared.playMusic()
      case .paused: BrewAudio.shared.pauseMusic()
      case .finished: BrewAudio.shared.stop()
      case .notStarted: break
      }
    }
    .onChange(of: sound) { _, on in
      if on, state.phase == .running {
        BrewAudio.shared.playMusic()
      } else if !on {
        BrewAudio.shared.stop()
      }
    }
    .onAppear {
      Self.showing = setup.recipeID
      UIApplication.shared.isIdleTimerDisabled = true
    }
    #if DEBUG
      // Screenshots: `-timerHoldAt <s>` starts the brew and holds it at that second;
      // with `-timerEnd` it then finishes.
      .onAppear {
        guard let at = HeldTimerClock.holdAt, state.phase == .notStarted, at > 0 else { return }
        session.start()
        HeldTimerClock.offset = at
        session.tick(cues: false)
        if ProcessInfo.processInfo.arguments.contains("-timerEnd") { session.finish() }
      }
    #endif
    .onDisappear {
      startDeadline = nil
      if Self.showing == setup.recipeID { Self.showing = nil }
      UIApplication.shared.isIdleTimerDisabled = false
      BrewAudio.shared.stop()
    }
  }

  private var header: some View {
    VStack(spacing: DS.Space.md) {
      if let song = BrewAudio.shared.nowPlaying, session.outcome == nil { musicBar(song) }
      progress
    }
  }

  /// The song playing in one slim row: title and artist, previous, play or pause, next,
  /// and how far into the song along the bottom edge.
  private func musicBar(_ song: String) -> some View {
    let audio = BrewAudio.shared
    let paused = audio.musicPaused || state.phase == .paused
    let parts = song.components(separatedBy: " · ")
    let artist = parts.dropFirst().joined(separator: " · ")
    return VStack(spacing: 0) {
      HStack(spacing: DS.Space.sm) {
        Equalizer(playing: !paused && !reduceMotion)
        Text(
          "\(Text(parts[0]).font(.footnote.weight(.semibold)).foregroundStyle(DS.ink))\(Text(artist.isEmpty ? "" : " · " + artist).font(.caption).foregroundStyle(DS.ink2))"
        )
        .lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Now playing: \(song)")
        .accessibilityIdentifier("timer.music.title")
        Group {
          Button("Previous song", systemImage: "backward.fill") { audio.skip(by: -1) }
            .accessibilityIdentifier("timer.music.previous")
          Button(
            paused ? "Play music" : "Pause music", systemImage: paused ? "play.fill" : "pause.fill"
          ) {
            audio.toggleMusic()
          }
          .foregroundStyle(DS.bg)
          .frame(width: 30, height: 30)
          .background(DS.accent, in: Circle())
          .accessibilityIdentifier("timer.music.pause")
          Button("Next song", systemImage: "forward.fill") { audio.skip(by: 1) }
            .accessibilityIdentifier("timer.music.next")
        }
        .labelStyle(.iconOnly).font(.footnote).foregroundStyle(DS.ink)
        .frame(width: DS.Size.minTap, height: DS.Size.minTap).contentShape(Rectangle())
        .buttonStyle(.borderless)
      }
      .padding(.leading, DS.Space.md).padding(.trailing, DS.Space.xs)
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Rectangle().fill(DS.line.opacity(0.35))
          Rectangle().fill(DS.accent).frame(width: g.size.width * audio.songProgress)
        }
      }
      .frame(height: 3)
      .accessibilityHidden(true)
    }
    .background(DS.paper)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .sensoryFeedback(.selection, trigger: song)
  }

  /// One press turns on the ticks, the step chimes and the music, even on silent.
  private var soundPrompt: some View {
    Button {
      sound = true
      BrewAudio.shared.chime()
    } label: {
      HStack(spacing: DS.Space.md) {
        Image(systemName: "speaker.wave.3.fill").font(.title.weight(.semibold))
          .foregroundStyle(DS.onSignal).frame(width: 56, height: 56)
          .background(DS.signal, in: Circle())
        VStack(alignment: .leading, spacing: 2) {
          Text("Tap for sound and music").font(DS.Font.headline).foregroundStyle(DS.ink)
          Text("A tick each second, a chime at each step, and soft music. Plays on silent too.")
            .font(.footnote).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
      .padding(DS.Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        DS.paper, in: RoundedRectangle(cornerRadius: max(DS.radius, 18), style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: max(DS.radius, 18), style: .continuous)
          .strokeBorder(DS.accent, lineWidth: 2)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(PressableStyle())
    .accessibilityElement(children: .combine)
    .accessibilityHint("Turns on timer sounds and music")
    .accessibilityIdentifier("timer.sound.prompt")
  }

  // MARK: Step timing

  /// When the current step group starts and when the next one does (or the target).
  private var span: (start: Double, end: Double)? {
    guard running, let group = currentGroup else { return nil }
    let start = Double(plan.steps[groups[group][0]].startOffsetS)
    let end =
      group + 1 < groups.count
      ? Double(plan.steps[groups[group + 1][0]].startOffsetS) : Double(plan.totalDurationS)
    return (start, end)
  }

  private var toNext: Double { span.map { max($0.end - state.elapsedS, 0) } ?? 0 }

  /// How far through the current step, 0...1.
  private var stepFraction: Double {
    guard let span, span.end > span.start else { return state.targetReached ? 1 : 0 }
    return min(max((state.elapsedS - span.start) / (span.end - span.start), 0), 1)
  }

  /// Each step as a plain command, with how long your hands are busy and the valve after it.
  private var cues: [StepCue] {
    StepCue.cues(
      plan: plan, kinds: setup.stepKinds, method: setup.methodKey, units: units)
  }

  private var cue: StepCue? {
    cues.indices.contains(currentGroup ?? 0) ? cues[currentGroup ?? 0] : nil
  }

  /// The hands-on start of the step (pouring, closing the valve, stirring); the rest is
  /// hands off.
  private var handsOn: Bool {
    guard let span, let cue, !state.targetReached else { return false }
    guard let doS = cue.doS else { return true }
    return state.elapsedS - span.start < min(doS, span.end - span.start)
  }

  /// The last five seconds before a step change or the target, once your hands are free:
  /// a short step (open the valve) says what to do before it says what comes next.
  private var soon: Bool {
    state.phase == .running && !state.targetReached && span != nil && toNext <= 5 && !handsOn
  }

  private var countdown: String { RecipeFormat.clock(Int(toNext.rounded(.up))) }

  // MARK: Progress

  /// One segment per step, as wide as the step is long; the step and the time below.
  private var progress: some View {
    let total = Double(plan.totalDurationS)
    let starts = groups.map { Double(plan.steps[$0[0]].startOffsetS) }
    let lengths = starts.indices.map {
      (starts.indices.contains($0 + 1) ? starts[$0 + 1] : total) - starts[$0]
    }
    let current = currentGroup ?? (state.phase == .notStarted ? -1 : groups.count)
    return VStack(spacing: DS.Space.xs) {
      GeometryReader { g in
        let gap: CGFloat = 4
        let width = max(g.size.width - gap * CGFloat(groups.count - 1), 0)
        HStack(spacing: gap) {
          ForEach(groups.indices, id: \.self) { group in
            let fill =
              session.outcome != nil || group < current
              ? 1 : group == current ? stepFraction : 0
            ZStack(alignment: .leading) {
              Capsule().fill(fg.opacity(0.22))
              Capsule().fill(hot ? DS.fieldSoft : DS.accent)
                .frame(width: width * lengths[group] / total * fill)
            }
            .frame(width: width * lengths[group] / total)
          }
        }
      }
      .frame(height: 8)
      .animation(reduceMotion ? nil : .linear(duration: 0.25), value: state.elapsedS)
      .accessibilityHidden(true)
      HStack(alignment: .firstTextBaseline) {
        Text(statusLine).foregroundStyle(soft)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("timer.status")
        Spacer(minLength: DS.Space.sm)
        Text(
          "\(RecipeFormat.clock(Int(state.elapsedS))) / \(RecipeFormat.clock(plan.totalDurationS))"
        )
        .monospacedDigit().foregroundStyle(soft)
        .accessibilityLabel("Elapsed time")
        .accessibilityValue(RecipeFormat.spokenTime(Int(state.elapsedS)))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("timer.elapsed")
      }
      .font(.footnote.weight(.medium))
    }
  }

  /// Where the brew is, in words; the UI tests read it.
  private var statusLine: String {
    let count = groups.count
    switch state.phase {
    case .notStarted: return "Ready · \(count) steps"
    case .finished(let early): return early ? "Ended early" : "All \(count) steps done"
    case .running, .paused:
      var line =
        state.targetReached
        ? "Target reached · \(RecipeFormat.clock(Int(state.overtimeS))) over"
        : "Step \((currentGroup ?? 0) + 1) of \(count)"
      if state.phase == .paused { line += " · Paused" }
      return line
    }
  }

  // MARK: Instruction, cup and countdown

  /// What the brew is doing, in a word or two.
  private var chip: String {
    switch state.phase {
    case .notStarted: "Ready"
    case .paused: "Paused"
    default:
      state.targetReached
        ? "Target reached"
        : soon
          ? "Get ready" : handsOn ? cue?.nowChip ?? "Do it now" : "Hands off"
    }
  }

  /// How much of the recipe's water should be in by now, 0...1: each pour runs at a steady
  /// kettle's speed, then holds. A recipe with no weights fills with the time instead.
  private var poured: Double {
    guard state.phase != .notStarted else { return 0 }
    let targets = plan.steps.compactMap { step in
      step.targetCumulativeWaterG.map { (start: Double(step.startOffsetS), grams: $0) }
    }
    guard let total = targets.map(\.grams).max(), total > 0 else {
      return min(state.elapsedS / Double(max(plan.totalDurationS, 1)), 1)
    }
    var water = 0.0
    for target in targets where target.grams > water {
      let since = state.elapsedS - target.start
      if since <= 0 { break }
      water = min(target.grams, water + since * StepCue.pourGramsPerS)
      if water < target.grams { break }
    }
    return water / total
  }

  /// Steam over the cup once something hot is in it: more while the water goes in, less
  /// while it rests. None before the first pour, and none for a cold or iced brew.
  private var steam: Double {
    guard poured > 0 else { return 0 }
    return handsOn && state.phase == .running ? min(restingSteam * 1.8, 1) : restingSteam
  }

  private var restingSteam: Double {
    setup.scaled.includesIce || setup.methodKey == "cold-brew" ? 0 : 0.55
  }

  /// The cup filling beside the countdown to the next step.
  private var dial: some View {
    let number =
      state.phase == .notStarted
      ? RecipeFormat.clock(plan.totalDurationS)
      : state.targetReached ? "+" + RecipeFormat.clock(Int(state.overtimeS)) : countdown
    let caption =
      state.phase == .notStarted
      ? "total brew time"
      : state.targetReached
        ? "past the target"
        : (currentGroup ?? 0) + 1 < groups.count ? "until next step" : "until done"
    let stacked = dts.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(spacing: DS.Space.sm))
      : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.lg))
    return layout {
      PourCup(
        fraction: poured, line: fg,
        fill: AppStyle.current == .sundayStudio ? DS.liquid : hot ? DS.onField : DS.liquid,
        steam: steam
      )
      .frame(width: stacked ? 132 : 168, height: stacked ? 132 : 168)
      .animation(reduceMotion ? nil : .linear(duration: 0.25), value: poured)
      VStack(alignment: stacked ? .center : .leading, spacing: 0) {
        Text(number)
          .font(DS.flavor.timerReadout).monospacedDigit()
          .foregroundStyle(fg)
          .minimumScaleFactor(0.5).lineLimit(1)
          .dynamicTypeSize(...DS.readoutCap)
          .contentTransition(.numericText(countsDown: true))
        Text(caption).font(.subheadline.weight(.semibold)).foregroundStyle(soft)
      }
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(chip), \(caption)")
    .accessibilityValue(number)
    .accessibilityIdentifier("timer.countdown")
  }

  private var instruction: some View {
    // Ready and the hands-on part say what to do; after it, what to leave alone.
    let doing = state.phase == .notStarted || handsOn
    let title =
      state.targetReached
      ? "Let it finish draining" : (doing ? cue?.title : cue?.waitTitle) ?? ""
    let detail =
      state.targetReached
      ? "Finish brew when the last drops are through." : doing ? cue?.detail : cue?.waitDetail
    return VStack(spacing: DS.Space.sm) {
      Text(chip).font(.subheadline.weight(.bold))
        .foregroundStyle(hot ? DS.field : DS.ink2)
        .padding(.horizontal, DS.Space.md).padding(.vertical, DS.Space.xs)
        .background(hot ? DS.fieldSoft : DS.tile, in: Capsule())
        .contentTransition(.opacity)
      // A new step rises into place while the old one lifts away, so the change reads as
      // a move forward and not as words quietly swapping. Reduce Motion cross-fades.
      VStack(spacing: DS.Space.sm) {
        Text(title)
          .font(DS.Font.pageTitle).foregroundStyle(fg)
          .dynamicTypeSize(...DS.displayCap).minimumScaleFactor(0.6).lineLimit(3)
          .accessibilityAddTraits(.isHeader)
        if let detail {
          Text(detail).font(.body.weight(.medium)).foregroundStyle(soft)
        }
      }
      .id(currentGroup)
      .transition(
        reduceMotion
          ? .opacity
          : .asymmetric(
            insertion: .offset(y: 28).combined(with: .opacity),
            removal: .offset(y: -28).combined(with: .opacity)))
      if let open = cue?.valveOpen, !doing, !state.targetReached { valveBadge(open: open) }
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity)
    .contentTransition(.opacity)
    .animation(reduceMotion ? .easeOut(duration: DS.Motion.local) : textMotion, value: currentGroup)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("timer.current")
  }

  /// Where the valve stands, always in view on a brewer that has one.
  private func valveBadge(open: Bool) -> some View {
    Label(
      open ? "Valve open" : "Valve closed",
      systemImage: open ? "arrow.down.circle.fill" : "xmark.circle.fill"
    )
    .font(.subheadline.weight(.semibold)).foregroundStyle(DS.ink)
    .padding(.horizontal, DS.Space.md).padding(.vertical, DS.Space.xs)
    .background(DS.paper, in: Capsule())
    .contentTransition(.opacity)
    .accessibilityIdentifier("timer.valve")
  }

  /// What comes next, what to do, and the countdown to it.
  private var upcoming: (kicker: String, action: String, countdown: String?) {
    switch state.phase {
    case .notStarted: return ("First", cues.first?.title ?? "", nil)
    case .finished: return ("Done", "Reached \(RecipeFormat.clock(Int(state.elapsedS))).", nil)
    case .running, .paused:
      if state.targetReached { return ("Now", "Finish when it has drained.", nil) }
      if let group = currentGroup, group + 1 < groups.count {
        return (soon ? "Get ready" : "Next", cues[group + 1].title, countdown)
      }
      return ("Last step", "Finish at \(RecipeFormat.clock(plan.totalDurationS))", nil)
    }
  }

  /// The next step in advance, in one strip; in the last five seconds it turns into the
  /// field's second colour with a larger count, so the change never arrives unannounced.
  private var nextUp: some View {
    let next = upcoming
    let text = soon ? DS.field : fg
    let layout =
      dts.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.md))
    return layout {
      Label(next.kicker, systemImage: "arrow.right.circle.fill")
        .labelStyle(.titleAndIcon)
        .font(.subheadline.weight(.heavy)).textCase(.uppercase)
        .foregroundStyle(soon ? DS.field : hot ? soft : DS.accent)
      Text(next.action).font(DS.Font.headline).foregroundStyle(text)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentTransition(.opacity)
      if let countdown = next.countdown {
        Text(soon ? countdown : "in \(countdown)")
          .font(soon ? DS.Font.dataLarge : DS.Font.headline).monospacedDigit()
          .foregroundStyle(text)
          .contentTransition(.numericText(countsDown: true))
      }
    }
    .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.sm)
    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
    .background(
      soon ? DS.fieldSoft : hot ? fg.opacity(0.14) : DS.accent.opacity(0.14),
      in: RoundedRectangle(cornerRadius: 28, style: .continuous)
    )
    // Off the pour the card sits on the plain background, so an accent rim lifts it out.
    .overlay(
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .strokeBorder(DS.accent, lineWidth: soon || hot ? 0 : 1.5)
    )
    .animation(motion, value: soon)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      [next.kicker, next.action, next.countdown.map { "in \($0)" }].compactMap { $0 }
        .joined(separator: ", ")
    )
    .accessibilityIdentifier("timer.next")
  }

  /// The finish is its own moment: the time reached, then one next step. Nothing moves
  /// on until the user taps it.
  private var finishedBanner: some View {
    let early = session.outcome?.endedEarly == true
    return VStack(spacing: DS.Space.xs) {
      // The full cup; ended early, as far as the pour got.
      PourCup(fraction: early ? poured : 1, steam: early && poured == 0 ? 0 : restingSteam)
        .frame(width: 132, height: 132)
        .padding(.bottom, DS.Space.sm)
      Text(early ? "Brew ended" : "Brew finished").font(DS.Font.headline)
        .foregroundStyle(DS.accent)
        .accessibilityAddTraits(.isHeader)
      Text(RecipeFormat.clock(Int(state.elapsedS)))
        .font(DS.flavor.timerReadout).monospacedDigit().foregroundStyle(DS.ink)
        .minimumScaleFactor(0.5).lineLimit(1)
        .dynamicTypeSize(...DS.readoutCap)
        .accessibilityLabel(RecipeFormat.spokenTime(Int(state.elapsedS)))
      Text("Rate it after this cup, or while you sip.")
        .font(.subheadline).foregroundStyle(DS.ink2)
    }
    .multilineTextAlignment(.center)
    .padding(DS.Space.lg)
    .frame(maxWidth: .infinity)
    .scaleEffect(finishedShown || reduceMotion ? 1 : 0.94)
    .opacity(finishedShown ? 1 : 0)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("timer.finished")
    .onAppear {
      withAnimation(reduceMotion ? .easeOut(duration: 0.2) : DS.flavor.motion.transition) {
        finishedShown = true
      }
    }
  }

  // MARK: Controls

  private var controls: some View {
    VStack(spacing: DS.Space.sm) {
      // Pinned above the controls, so the next step is always in view ahead of time.
      if session.outcome == nil { nextUp }
      // Cobalt on cream, and inside out on the field.
      Button(primaryTitle.dsTitle, action: primaryAction)
        .buttonStyle(
          FieldButtonStyle(
            fill: hot ? DS.onField : DS.signal, label: hot ? DS.field : DS.onSignal)
        )
        .disabled(logged)
        .accessibilityLabel(primaryTitle)
        .accessibilityIdentifier("timer.primary")
      if session.outcome != nil, !logged {
        SteelButton(title: "Rate while sippin’", kind: .secondary, action: rateNow)
          .accessibilityIdentifier("timer.rateNow")
        Button("Skip rating", action: skipRating)
          .font(.body.weight(.semibold)).foregroundStyle(fg)
          .frame(maxWidth: .infinity, minHeight: DS.Size.minTap)
          .accessibilityIdentifier("timer.skipRating")
      }
      if running {
        let layout =
          dts.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: DS.Space.sm))
          : AnyLayout(HStackLayout(spacing: DS.Space.sm))
        layout {
          if state.targetReached {
            textButton(state.phase == .paused ? "Resume" : "Pause", id: "timer.pause") {
              state.phase == .paused ? session.resume() : session.pause()
            }
          } else {
            textButton("Skip step", id: "timer.skip") { session.skipToNextStep() }
            textButton("End brew", id: "timer.end") { confirmsEnd = true }
          }
        }
      }
    }
    .animation(motion, value: state.targetReached)
  }

  private func textButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .font(.body.weight(.semibold)).foregroundStyle(fg)
      .frame(maxWidth: .infinity, minHeight: DS.Size.minTap)
      .accessibilityIdentifier(id)
  }

  private var primaryTitle: String {
    switch state.phase {
    case .notStarted:
      startDeadline != nil ? "Cancel · \(secondsLeft)" : (useCountdown ? "Start in 3s" : "Start")
    case .running: state.targetReached ? "Finish brew" : "Pause"
    case .paused: state.targetReached ? "Finish brew" : "Resume"
    case .finished: logged ? "Brew logged" : "Rate after this cup"
    }
  }

  private func primaryAction() {
    guard Date().timeIntervalSince(lastPrimaryTap) > 0.5 else { return }
    lastPrimaryTap = Date()
    switch state.phase {
    case .notStarted:
      if startDeadline != nil {
        startDeadline = nil
      } else if useCountdown {
        secondsLeft = 3
        startDeadline = .now + .seconds(3)
        AccessibilityNotification.Announcement.urgent("Starting in three seconds")
      } else {
        session.start()
      }
    case .running: state.targetReached ? session.finish() : session.pause()
    case .paused: state.targetReached ? session.finish() : session.resume()
    case .finished: rateLater()
    }
  }

  private var finishedSeed: BrewFormSeed? {
    corrected
      ?? session.outcome.map { setup.seed(elapsedS: $0.elapsedS, endedEarly: $0.endedEarly) }
  }

  private func rateNow() { seed = finishedSeed }

  /// Saves the brew to the Journal as it stands, with no rating and nothing left
  /// unsaved. Recipe, bean, grinder and amounts come from the same seed the form uses.
  private func skipRating() {
    guard let seed = finishedSeed else { return }
    let draftStore = BrewFormView.draft(for: seed) ?? .newBrew()
    let model = BrewFormModel(seed: seed, store: Store(context: context), draftStore: draftStore)
    guard model.save() else {
      laterError = "This brew could not be saved. Rate it now to keep it."
      return
    }
    logged = true
    router?.showJournal()
  }

  /// Saves the brew as an unsaved brew in the Journal, the same draft the form
  /// would write, so rating it later opens with the time and amounts in place.
  private func rateLater() {
    guard let seed = finishedSeed else { return }
    let draftStore = BrewFormView.draft(for: seed) ?? .newBrew()
    let model = BrewFormModel(seed: seed, store: Store(context: context), draftStore: draftStore)
    if model.notice?.kind == .error {
      laterError = "This brew could not be saved for later. Rate it now to keep it."
      return
    }
    logged = true
    router?.showJournal(savedLater: draftStore.fileURL.deletingPathExtension().lastPathComponent)
  }

  // MARK: Accessibility

  /// Tells VoiceOver which step began, in the words on the screen, since it changes
  /// without a tap. Spoken ahead of the ticking clock so the step is never talked over.
  private func announce(group: Int?) {
    guard let group, cues.indices.contains(group), state.phase == .running else { return }
    let words = ["Step \(group + 1) of \(groups.count)", cues[group].title, cues[group].detail]
    AccessibilityNotification.Announcement.urgent(
      words.compactMap { $0 }.joined(separator: ". "))
  }
}

/// Four bars that bob while the music plays and rest when it is paused.
private struct Equalizer: View {
  let playing: Bool

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 12, paused: !playing)) { context in
      let t = context.date.timeIntervalSinceReferenceDate
      HStack(alignment: .bottom, spacing: 2) {
        ForEach(0..<4, id: \.self) { i in
          Capsule()
            .frame(
              width: 3,
              height: playing ? 4 + 10 * abs(sin(t * (2.5 + Double(i) * 0.7) + Double(i))) : 4)
        }
      }
      .frame(height: 14, alignment: .bottom)
    }
    .foregroundStyle(DS.accent)
    .accessibilityHidden(true)
  }
}

/// The same run can already have notes if the user backed out of Rate now.
private struct FinishWeights: View {
  let run: BrewFormSeed
  let units: UnitPreferences
  let espresso: Bool
  let apply: (BrewFormSeed) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var dose: String
  @State private var water: String
  @State private var output: String
  @State private var failed = false

  init(
    run: BrewFormSeed, units: UnitPreferences, espresso: Bool,
    apply: @escaping (BrewFormSeed) -> Void
  ) {
    self.run = run
    self.units = units
    self.espresso = espresso
    self.apply = apply
    let current = DraftStore.all().first { $0.draft.sourceKey == run.sessionKey }?.draft
    func display(_ grams: Double) -> String {
      units.displayWeight(grams: grams).formatted(
        .number.grouping(.never).precision(.fractionLength(0...3)))
    }
    _dose = State(initialValue: display(current?.doseG ?? run.actualDoseG ?? run.doseG))
    _water = State(initialValue: display(current?.waterG ?? run.actualWaterG ?? run.waterG))
    _output = State(initialValue: (current?.yieldG ?? run.yieldG).map(display) ?? "")
  }

  private var measured: BrewFormSeed? {
    var result = run
    guard let d = units.measuredGrams(dose), let w = units.measuredGrams(water) else { return nil }
    result.actualDoseG = d
    result.actualWaterG = w
    result.yieldG = units.measuredGrams(output)
    return output.isEmpty || result.yieldG != nil ? result : nil
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          field("Dose", $dose)
          if espresso {
            field("Yield", $water)
          } else {
            field("Water", $water)
            field("Yield", $output)
          }
        } footer: {
          if espresso {
            Text("Yield is the weight in the cup. Recipe targets stay unchanged.")
          } else {
            Text(
              "Yield is the weight in the cup. Leave it blank if unmeasured. Recipe targets stay unchanged."
            )
          }
        }
        if measured == nil { Text("Enter weights greater than zero, up to 100 kg.") }
        if failed { Text("Couldn't update the draft. Try again.") }
      }
      .navigationTitle("Measurements")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            guard let measured else { return }
            if let store = BrewFormView.draft(for: run) {
              guard case .draft(var draft) = store.load() else {
                failed = true
                return
              }
              draft.doseG = measured.actualDoseG
              draft.waterG = measured.actualWaterG
              draft.yieldG = measured.yieldG
              guard case .success = store.save(draft) else {
                failed = true
                return
              }
            }
            apply(measured)
            dismiss()
          }.disabled(measured == nil)
        }
      }
    }
  }

  private func field(_ title: String, _ value: Binding<String>) -> some View {
    LabeledContent(title) {
      TextField(title, text: value)
        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        .accessibilityIdentifier("timer.measure.\(title)")
      Text(units.weightSymbol)
    }
  }
}

extension UnitPreferences {
  func measuredGrams(_ text: String) -> Double? {
    guard let value = Double(text.replacingOccurrences(of: ",", with: ".")) else { return nil }
    let grams = grams(fromDisplayWeight: value)
    return grams.isFinite && grams > 0 && grams <= 100_000 ? grams : nil
  }
}

extension BrewFormSeed {
  fileprivate func measurementSummary(_ units: UnitPreferences, espresso: Bool) -> String {
    var parts = [
      "Dose \(RecipeFormat.weight(actualDoseG ?? doseG, units))",
      "\(espresso ? "Yield" : "Water") \(RecipeFormat.weight(actualWaterG ?? waterG, units))",
    ]
    if let yieldG { parts.append("Yield \(RecipeFormat.weight(yieldG, units))") }
    return parts.joined(separator: " · ")
  }
}
