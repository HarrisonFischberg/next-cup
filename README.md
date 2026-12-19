# Next Cup

Next Cup is an iPhone coffee journal. Record a brew, compare it with earlier cups and decide what to change next time.

## From beans to journal

- Save beans and recipes, then choose a brew method, dose, grind and water amount.
- Follow a timed recipe with audio cues and a Live Activity. Bundled music works offline.
- Record tasting notes and revisit earlier recipes in the journal.
- Optionally add your own provider key in Settings for AI assistance with bag photos, recipe imports and dialing in. These requests require a network connection. Leave the key blank to use the local journal.

## Screenshots

| Next cup | Brew timer | Journal |
| --- | --- | --- |
| <img src="store/ios/screenshots/en-US/1-next-cup-6.5.png" width="225" alt="Next cup recommendation"> | <img src="store/ios/screenshots/en-US/4-timer-6.5.png" width="225" alt="Timed brew steps"> | <img src="store/ios/screenshots/en-US/6-journal-6.5.png" width="225" alt="Brew journal"> |

## Build and run

Use a Mac with Xcode 27 and an iOS 27 iPhone simulator. Both the Xcode project and NextCupKit specify iOS 27 as the minimum.

```sh
git clone https://github.com/HarrisonFischberg/next-cup.git
cd next-cup
open NextCup.xcodeproj
```

Choose the NextCup scheme, select the simulator and press Command-R. For a physical device, configure the signing team for the app and Live Activity extension.

To build from Terminal and run the standalone package tests on macOS 15 or later, run

```sh
xcodebuild -project NextCup.xcodeproj -scheme NextCup -destination 'generic/platform=iOS Simulator' build
swift test --package-path Packages/NextCupKit
```

For app tests, choose NextCupTests in Xcode's Test navigator and run the suite on the simulator. The UI capture tests run separately. Use `scripts/store-screenshots.sh` to refresh the framed images. Keep raw captures local.

## Architecture

- [NextCup](NextCup) contains the SwiftUI app, shared design system, feature screens and SwiftData persistence.
- [NextCupKit](Packages/NextCupKit) isolates domain models, coffee taxonomy, import logic and AI integrations for testing without a simulator.
- [NextCupLiveActivity](NextCupLiveActivity) presents the brewing timer outside the app. [BrewAudio](NextCup/Features/Timer/BrewAudio.swift) plays tracks from the app bundle.
