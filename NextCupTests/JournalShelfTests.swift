import Foundation
import Testing

@testable import NextCup

@MainActor
@Suite("JournalShelf")
struct JournalShelfTests {
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }()

  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }

  @Test func brewsAreGroupedByMonthAndOldYearsAreNamed() {
    let now = date(2026, 12, 21)
    let brews = [
      Brew(date: date(2026, 12, 20)), Brew(date: date(2026, 12, 1, 0)),
      Brew(date: date(2026, 11, 30, 23)), Brew(date: date(2025, 12, 5)),
    ]
    let newest = JournalSection.sections(brews, sort: .newest, now: now, calendar: calendar)
    #expect(newest.map(\.title) == ["December", "November", "December 2025"])
    #expect(newest.map(\.brews.count) == [2, 1, 1])
    #expect(Set(newest.map(\.id)).count == 3)

    let oldest = JournalSection.sections(
      brews.reversed(), sort: .oldest, now: now, calendar: calendar)
    #expect(oldest.map(\.title) == ["December 2025", "November", "December"])
    #expect(oldest.flatMap(\.brews) == brews.reversed())
  }

  @Test func ratingOrderIsOneSection() {
    let brews = [Brew(date: date(2026, 10, 1)), Brew(date: date(2026, 12, 1))]
    let sections = JournalSection.sections(brews, sort: .topGrade, calendar: calendar)
    #expect(sections.map(\.title) == ["Highest rating"])
    #expect(sections[0].brews == brews)
    #expect(JournalSection.sections([], sort: .topGrade).isEmpty)
  }

  @Test func shelvesHoldEveryBrewInOrder() {
    let brews = (1...7).map { Brew(date: date(2026, 12, $0)) }
    let section = JournalSection(id: "a", title: "December", brews: brews)
    #expect(section.shelves(of: 3).map(\.count) == [3, 3, 1])
    #expect(section.shelves(of: 3).flatMap { $0 } == brews)
  }

  @Test func daysReadTheWayPeopleSayThem() {
    let now = date(2026, 12, 21, 1)
    func day(_ date: Date) -> String { JournalSection.day(date, now: now, calendar: calendar) }
    #expect(day(date(2026, 12, 21, 0)) == "Today")
    #expect(day(date(2026, 12, 20, 23)) == "Yesterday")
    #expect(day(date(2026, 12, 15)) == "Tue")
    #expect(day(date(2026, 12, 14)) == "Dec 14")
  }

  @Test func aZeroRatingIsNotRated() {
    let brew = Brew(date: .now)
    #expect(!brew.isRated)
    brew.ratingTenths = 0
    #expect(!brew.isRated)
    brew.ratingTenths = 5
    #expect(brew.isRated)
  }
}
