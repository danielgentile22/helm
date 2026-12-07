import XCTest
@testable import Helm

/// Where a helm://routine|service link lands on Background, given the list on hand.
final class LandingTests: XCTestCase {
    private let linkAt = Date(timeIntervalSince1970: 1_000_000)
    private var before: Date { linkAt.addingTimeInterval(-30) }
    private var after: Date { linkAt.addingTimeInterval(1) }

    private func land(_ kind: CardKind, _ name: String, routines: [String]?, services: [String]? = [],
                      startedAt: Date?, failedAfterLink: Bool = false) -> BackgroundStore.Landing {
        BackgroundStore.landing(CardFocus(kind: kind, name: name, at: linkAt), routines: routines,
                              services: routines == nil ? nil : services, valueStartedAt: startedAt, failedAfterLink: failedAfterLink)
    }

    func testACardOnlyInTheFirstRefreshAfterTheLinkIsFound() {
        // The cached list lacks it: refresh once rather than fall back.
        XCTAssertEqual(land(.routine, "lisbon-sync", routines: ["backup"], startedAt: before), .refetch)
        // The refresh that started after the link has it.
        XCTAssertEqual(land(.routine, "lisbon-sync", routines: ["backup", "lisbon-sync"], startedAt: after), .card(.routine, "lisbon-sync"))
    }

    func testTheFallbackWaitsForTheFreshList() {
        XCTAssertEqual(land(.routine, "dashboard", routines: ["backup"], services: ["dashboard"], startedAt: before), .refetch)
        XCTAssertEqual(land(.routine, "dashboard", routines: ["backup"], services: ["dashboard"], startedAt: after), .card(.service, "dashboard"))
        XCTAssertEqual(land(.routine, "gone", routines: ["backup"], startedAt: after), .top)
    }

    func testACachedHitLandsAtOnce() {
        XCTAssertEqual(land(.routine, "backup", routines: ["backup"], startedAt: before), .card(.routine, "backup"))
    }

    func testAFailedRefreshAfterTheLinkEndsTheWait() {
        XCTAssertEqual(land(.routine, "gone", routines: ["backup"], startedAt: before, failedAfterLink: true), .top)
        XCTAssertEqual(land(.routine, "backup", routines: nil, startedAt: nil, failedAfterLink: true), .drop)
        XCTAssertEqual(land(.routine, "backup", routines: nil, startedAt: nil), .wait)
    }
}
