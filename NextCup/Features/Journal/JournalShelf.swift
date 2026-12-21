import NextCupKit
import SwiftUI

/// How the Journal shows its brews: cups on a shelf, or the cards with every number.
enum JournalLayout: String, CaseIterable, Identifiable {
  case shelf, list

  var id: String { rawValue }
  var title: String { rawValue.capitalized }
}

/// Brews under one heading, in the order the journal's filter gave them.
struct JournalSection: Identifiable, Equatable {
  /// The first brew's month, so a section keeps its identity as brews come and go.
  let id: String
  let title: String
  var brews: [Brew]

  /// One section per month; ordered by rating there are no months to follow, so one section
  /// says so.
  static func sections(
    _ brews: [Brew], sort: JournalSort, now: Date = .now, calendar: Calendar = .current
  ) -> [JournalSection] {
    guard !brews.isEmpty else { return [] }
    guard sort != .topGrade else {
      return [JournalSection(id: "topGrade", title: sort.title, brews: brews)]
    }
    let thisYear = calendar.component(.year, from: now)
    var sections: [JournalSection] = []
    // Brews come sorted by date, so only a brew outside the open month needs the calendar.
    var month: DateInterval?
    for brew in brews {
      if let month, brew.date >= month.start, brew.date < month.end {
        sections[sections.count - 1].brews.append(brew)
        continue
      }
      month = calendar.dateInterval(of: .month, for: brew.date)
      let parts = calendar.dateComponents([.year, .month], from: brew.date)
      let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide)
      sections.append(
        JournalSection(
          id: "\(parts.year ?? 0)-\(parts.month ?? 0)",
          title: brew.date.formatted(parts.year == thisYear ? style : style.year()),
          brews: [brew]))
    }
    return sections
  }

  /// The brews in shelves of `count`, the last one possibly short.
  func shelves(of count: Int) -> [[Brew]] {
    stride(from: 0, to: brews.count, by: count).map {
      Array(brews[$0..<min($0 + count, brews.count)])
    }
  }

  /// "Today", "Yesterday", "Thu" within the last week, then "Dec 15".
  static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
      ).day ?? 0
    let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    switch days {
    case 0: return "Today"
    case 1: return "Yesterday"
    case 2...6: return date.formatted(style.weekday(.abbreviated))
    default: return date.formatted(style.month(.abbreviated).day())
    }
  }
}

/// One brew on the shelf: its cup filled to its rating, standing on the shelf's line, then the
/// rating, the bean and the day. A brew without a rating is a dotted cup asking for one.
struct ShelfCell: View {
  let brew: Brew
  /// From the page, so a new day redraws the cup.
  let today: Date
  @Environment(\.dynamicTypeSize) private var dts

  private static let cupWidth: CGFloat = 84

  /// A free place at the end of a shelf: only the line, at the cups' height.
  struct Empty: View {
    var body: some View {
      VStack(spacing: 0) {
        ShelfCup(fraction: 0).frame(width: cupWidth).padding(.bottom, 3).hidden()
        ShelfLine()
      }
      .frame(maxWidth: .infinity)
    }
  }

  private var name: String { brew.beanNames.first ?? brew.method?.name ?? "Brew" }

  var body: some View {
    let lines = dts.isAccessibilitySize ? 2 : 1
    VStack(spacing: 0) {
      ShelfCup(fraction: brew.isRated ? Double(brew.ratingTenths ?? 0) / 100 : nil)
        .frame(width: Self.cupWidth)
        .padding(.bottom, 3)
      ShelfLine()
      VStack(spacing: 1) {
        HStack(spacing: DS.Space.xs) {
          if let tenths = brew.ratingTenths, brew.isRated {
            Text(Rating.text(tenths)).font(DS.Font.mono(.title3, .heavy)).foregroundStyle(DS.ink)
          } else {
            Text("Rate it").font(.callout.weight(.bold)).foregroundStyle(DS.accent)
          }
          if brew.isFavorite {
            Image(systemName: "star.fill").font(.caption2).foregroundStyle(DS.favorite)
          }
        }
        // One height for both, so names line up across a shelf.
        .frame(minHeight: 26)
        Text(name).font(.footnote.weight(.semibold)).foregroundStyle(DS.ink).lineLimit(lines)
        Text(JournalSection.day(brew.date, now: today)).font(.caption).foregroundStyle(DS.ink2)
          .lineLimit(lines)
      }
      .multilineTextAlignment(.center)
      .padding(.top, DS.Space.xs).padding(.horizontal, DS.Space.xs)
    }
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityHint(brew.isRated ? "Opens this brew" : "Opens this brew for tasting")
  }

  private var label: String {
    var parts = [brew.beanNames.isEmpty ? name : brew.beanNames.joined(separator: ", ")]
    parts.append(
      brew.isRated ? "Rated \(Rating.text(brew.ratingTenths ?? 0)) of 10" : "Not rated yet")
    if brew.isFavorite { parts.append("Favorite") }
    parts.append(JournalSection.day(brew.date, now: today))
    if let method = brew.method?.name, method != name { parts.append(method) }
    return parts.joined(separator: ", ")
  }
}

/// The shelf the cups stand on; each cell draws its own length, so a row of them is one line.
struct ShelfLine: View {
  var body: some View { Rectangle().fill(DS.ink).frame(height: 3).accessibilityHidden(true) }
}

extension Brew {
  /// A rating of 0 is "not rated", the way the rating scale saves it.
  var isRated: Bool { (ratingTenths ?? 0) > 0 }
}
