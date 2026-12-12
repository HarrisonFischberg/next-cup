import AVFoundation
import Observation

/// The brew's sounds: a soft clock tick-tock each second, a chime at a step change or the target,
/// and café jazz or quiet piano at 34% volume, one bundled track after another. The playback category
/// plays them with the ringer switch off, as a music app does, and mixes with other
/// audio. The `audio` background mode keeps them going while the app is closed and the brew
/// shows in the Dynamic Island. The tick and chime are made here, so there is no sound file
/// to license.
@MainActor @Observable
final class BrewAudio: NSObject, AVAudioPlayerDelegate {
  static let shared = BrewAudio()
  static let tickKey = "nextcup.timer.tick"
  static let musicKey = "nextcup.timer.music"
  static let musicVolume: Float = 0.34
  /// The bundled tracks (`brew-music-*.m4a`), each credited in docs/asset-licenses.md.
  static let tracks: [URL] =
    (Bundle.main.urls(forResourcesWithExtension: "m4a", subdirectory: nil)
    ?? []).filter { $0.lastPathComponent.hasPrefix("brew-music-") }

  /// Each track's name as credited in docs/asset-licenses.md.
  static let titles = [
    "brew-music-jazz-at-the-park": "Jazz at the Park",
    "brew-music-army-blues-kellis-number": "Kelli's Number · U.S. Army Blues",
    "brew-music-army-blues-not-on-the-bus": "Not On The Bus · U.S. Army Blues",
    "brew-music-satie-gymnopedie-1": "Gymnopédie No. 1 · Satie",
    "brew-music-chopin-nocturne-op55-1": "Nocturne Op. 55 No. 1 · Chopin",
    "brew-music-dixie-panama": "Panama · U.S. Air Force Dixie Players",
    "brew-music-dixie-clarinet-marmalade": "Clarinet Marmalade · U.S. Air Force Dixie Players",
    "brew-music-dixie-da-da-strain": "That Da-Da Strain · U.S. Air Force Dixie Players",
    "brew-music-dixie-tiger-rag": "Tiger Rag · U.S. Air Force Dixie Players",
    "brew-music-joplin-sunflower-slow-drag": "Sunflower Slow Drag · U.S. Marine Band",
    "brew-music-bach-goldberg-aria": "Goldberg Variations, Aria · Bach",
    "brew-music-bach-prelude-c": "Prelude No. 1 in C · Bach",
    "brew-music-bach-air": "Air on the G String · Bach",
    "brew-music-chopin-nocturne-op9-2": "Nocturne Op. 9 No. 2 · Chopin",
    "brew-music-schumann-traumerei": "Träumerei · Schumann",
    "brew-music-beethoven-moonlight": "Moonlight Sonata, Adagio · Beethoven",
    "brew-music-grieg-holberg-sarabande": "Holberg Suite, Sarabande · Grieg",
    "brew-music-debussy-danse-sacree": "Danse sacrée · Debussy",
  ]

  /// Band recordings mastered about 14 dB louder than the solo piano ones; they play
  /// quieter so the volume does not jump between songs.
  static let loud: Set<String> = [
    "brew-music-army-blues-kellis-number", "brew-music-army-blues-not-on-the-bus",
    "brew-music-bach-air", "brew-music-chopin-nocturne-op9-2",
    "brew-music-dixie-clarinet-marmalade", "brew-music-dixie-da-da-strain",
    "brew-music-dixie-panama", "brew-music-dixie-tiger-rag",
  ]

  /// The playing song's volume: `musicVolume`, or about 8 dB under it for a loud master.
  private var songVolume: Float {
    guard let name = music?.url?.deletingPathExtension().lastPathComponent else {
      return Self.musicVolume
    }
    return Self.loud.contains(name) ? Self.musicVolume * 0.4 : Self.musicVolume
  }

  /// The song playing or paused, for the now-playing bar; nil when there is no music.
  private(set) var nowPlaying: String?
  /// True when the user paused the song; the brew resuming leaves it paused.
  private(set) var musicPaused = false

  /// How far into the song, 0...1, for the music bar's progress line.
  var songProgress: Double {
    guard let music, music.duration > 0 else { return 0 }
    return music.currentTime / music.duration
  }

  @ObservationIgnored private let engine = AVAudioEngine()
  @ObservationIgnored private let node = AVAudioPlayerNode()
  @ObservationIgnored private let tickBuffer = BrewAudio.click(gain: 0.16, smoothing: 2)
  @ObservationIgnored private let tockBuffer = BrewAudio.click(gain: 0.11, smoothing: 6)
  /// Alternates tick and tock, as a clock does.
  @ObservationIgnored private var tocks = false
  @ObservationIgnored private let chimeBuffer = BrewAudio.tone(hz: 880, seconds: 0.45, gain: 0.6)
  @ObservationIgnored private var music: AVAudioPlayer?
  /// This brew's shuffled order, so previous goes back to the song before.
  @ObservationIgnored private var playlist: [URL] = []
  @ObservationIgnored private var position = 0
  /// True while the brew runs with music on, so a call, Siri or the app being closed can
  /// stop the song and `resume()` brings it back.
  @ObservationIgnored private var wantsMusic = false

  private override init() {
    super.init()
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: tickBuffer?.format)
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupted(_:)),
      name: AVAudioSession.interruptionNotification, object: nil)
  }

  /// A call or another app took the audio; when it hands it back and says to, the song carries on.
  @objc nonisolated private func interrupted(_ note: Notification) {
    let resumes = Self.resumesAfter(note.userInfo)
    Task { @MainActor in if resumes { self.resume() } }
  }

  /// True for an interruption that ended with the system's go-ahead to play again.
  nonisolated static func resumesAfter(_ info: [AnyHashable: Any]?) -> Bool {
    guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
      AVAudioSession.InterruptionType(rawValue: raw) == .ended,
      let options = info?[AVAudioSessionInterruptionOptionKey] as? UInt
    else { return false }
    return AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
  }

  /// Coming back to the brew, or after an interruption: the song plays again if it was
  /// playing before, and stays quiet if the user or the brew paused it. The timer calls it
  /// every running second while on screen, because the system can take the audio back
  /// without saying so, or refuse it for a moment on return. A player left silent is
  /// rebuilt where the song was, as muting and unmuting did by hand.
  func resume() {
    guard wantsMusic, !musicPaused, music?.isPlaying != true else { return }
    if let music, Self.on(Self.musicKey), !AVAudioSession.sharedInstance().isOtherAudioPlaying {
      let at = music.currentTime
      load(at: position, fadeIn: true)
      self.music?.currentTime = at
    }
    playMusic()
  }

  /// Brew sounds, the tick and the music all start on; the timer offers "Tap for sound
  /// and music" to anyone who turned them off. UI tests run silent unless they pass
  /// `-brewMusic` to check the now-playing bar.
  private static func on(_ key: String) -> Bool {
    let defaults = UserDefaults.standard
    return
      (!AppBootstrap.usesInMemoryStore
      || ProcessInfo.processInfo.arguments.contains("-brewMusic"))
      && defaults.object(forKey: SystemTimerHaptics.soundKey) as? Bool ?? true
      && defaults.object(forKey: key) as? Bool ?? true
  }

  /// True when the phone's volume is all the way down, so the screen can ask for it up.
  static var isMuted: Bool { AVAudioSession.sharedInstance().outputVolume < 0.05 }

  func tick() {
    guard Self.on(Self.tickKey) else { return }
    play(tocks ? tockBuffer : tickBuffer)
    tocks.toggle()
  }

  func chime() { if Self.on(SystemTimerHaptics.soundKey) { play(chimeBuffer) } }

  /// Starts or resumes the music, unless the user is already listening to something else
  /// or paused the song themselves.
  func playMusic() {
    wantsMusic = true
    guard Self.on(Self.musicKey), !Self.tracks.isEmpty, !musicPaused,
      !AVAudioSession.sharedInstance().isOtherAudioPlaying, activate()
    else { return }
    if music == nil {
      playlist = Self.tracks.shuffled()
      #if DEBUG
        // A held clock is a screenshot run: the same song every time.
        if HeldTimerClock.holdAt != nil {
          playlist = Self.tracks.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
      #endif
      load(at: 0, fadeIn: true)
    }
    music?.play()
    music?.setVolume(songVolume, fadeDuration: 1.5)
  }

  /// The pause button: holds the song until the user plays it again.
  func toggleMusic() {
    guard let music else { return }
    if music.isPlaying {
      music.pause()
      musicPaused = true
    } else {
      musicPaused = false
      playMusic()
    }
  }

  /// Next and previous wrap around the playlist; a paused song stays paused.
  func skip(by step: Int) {
    guard music != nil, !playlist.isEmpty else { return }
    load(at: (position + step + playlist.count) % playlist.count, fadeIn: false)
    if !musicPaused { music?.play() }
  }

  private func load(at index: Int, fadeIn: Bool) {
    music?.stop()
    position = index
    let url = playlist[index]
    music = try? AVAudioPlayer(contentsOf: url)
    music?.delegate = self
    music?.volume = fadeIn ? 0 : songVolume
    let name = url.deletingPathExtension().lastPathComponent
    nowPlaying = music == nil ? nil : Self.titles[name] ?? name
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    let ended = player.url
    Task { @MainActor in
      guard self.music?.url == ended else { return }
      self.skip(by: 1)
    }
  }

  /// The brew paused: the music waits with it, without counting as the user's pause.
  func pauseMusic() {
    wantsMusic = false
    music?.pause()
  }

  /// The brew is over or the screen is gone: silence, and hand the audio back.
  func stop() {
    wantsMusic = false
    music?.stop()
    music = nil
    nowPlaying = nil
    musicPaused = false
    node.stop()
    engine.stop()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func play(_ buffer: AVAudioPCMBuffer?) {
    guard let buffer, activate() else { return }
    if !engine.isRunning { try? engine.start() }
    guard engine.isRunning else { return }
    node.scheduleBuffer(buffer)
    if !node.isPlaying { node.play() }
  }

  private func activate() -> Bool {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, options: [.mixWithOthers])
      try session.setActive(true)
      return true
    } catch {
      return false
    }
  }

  /// A wall clock's tick: a few milliseconds of soft noise dying away, with no pitch to
  /// nag at you. More smoothing makes it duller, which is the tock.
  private static func click(gain: Float, smoothing: Int) -> AVAudioPCMBuffer? {
    let rate = 44_100.0
    let frames = AVAudioFrameCount(rate * 0.025)
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
      let samples = buffer.floatChannelData?[0]
    else { return nil }
    buffer.frameLength = frames
    var seed: UInt32 = 0x2545_F491
    var window = [Float](repeating: 0, count: smoothing)
    for frame in 0..<Int(frames) {
      // A fixed-seed generator, so every tick sounds the same.
      seed = seed &* 1_664_525 &+ 1_013_904_223
      window[frame % smoothing] = Float(seed >> 8) / Float(1 << 24) * 2 - 1
      let envelope = Float(exp(-Double(frame) / rate / 0.003))
      samples[frame] = gain * envelope * window.reduce(0, +) / Float(smoothing).squareRoot()
    }
    return buffer
  }

  /// A sine that dies away: the chime at a step change.
  private static func tone(hz: Double, seconds: Double, gain: Float) -> AVAudioPCMBuffer? {
    let rate = 44_100.0
    let frames = AVAudioFrameCount(rate * seconds)
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
      let samples = buffer.floatChannelData?[0]
    else { return nil }
    buffer.frameLength = frames
    for frame in 0..<Int(frames) {
      let t = Double(frame) / rate
      let envelope = exp(-t / (seconds / 5))
      samples[frame] = gain * Float(envelope * sin(2 * .pi * hz * t))
    }
    return buffer
  }
}
