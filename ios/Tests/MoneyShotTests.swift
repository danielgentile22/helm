import SwiftUI
import XCTest
@testable import Helm

/// Renders the Money widget's real views to PNGs. Skipped unless `TEST_RUNNER_MONEY_SHOTS` names
/// a folder. Fictional balances only (the demo cast).
@MainActor
final class MoneyShotTests: XCTestCase {
    private let now = HelmTime.instant("2026-12-07T17:41:00Z")!

    private var cases: [(String, MoneyState, MoneySelection)] {
        let fresh = MoneyAnswer.sample(now: now)
        var old = fresh
        old.fetchedAt = ISO8601DateFormatter().string(from: now.addingTimeInterval(-3 * 3600))
        let three = MoneySelection(accountIDs: ["sample-checking", "sample-savings", "sample-card"])
        return [
            ("net", .answered(fresh), MoneySelection()),
            ("net-month", .answered(fresh), MoneySelection(period: .month)),
            ("card", .answered(fresh), MoneySelection(accountIDs: ["sample-card"])),
            ("three", .answered(fresh), three),
            ("stale", .answered(old), MoneySelection()),
            ("no-helm", .unreachable(last: fresh), three),
            ("rejected", .rejected(last: nil), MoneySelection()),
            ("signed-out", .signedOut, MoneySelection()),
        ]
    }

    func testRenderShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["MONEY_SHOTS"] else {
            throw XCTSkip("set TEST_RUNNER_MONEY_SHOTS to a folder to render the widget")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sizes: [(String, HelmWidgetSize)] = [("small", .small), ("medium", .medium), ("large", .large),
                                                 ("xl", .extraLarge), ("wide", .wide)]
        for (name, state, selection) in cases {
            for (prefix, size) in sizes {
                try write(pair(state, selection, size: size), to: folder.appendingPathComponent("\(prefix)-\(name).png"))
            }
        }
    }

    /// Light and dark side by side, at the iPhone Pro Max widget sizes.
    private func pair(_ state: MoneyState, _ selection: MoneySelection, size: HelmWidgetSize) -> some View {
        HStack(spacing: 24) {
            one(state, selection, size: size).environment(\.colorScheme, .light)
            one(state, selection, size: size).environment(\.colorScheme, .dark)
        }
        .padding(24)
        .background(Color(white: 0.55))
    }

    /// iPhone Pro Max sizes; wide is iPad mini's Extra Large.
    private func one(_ state: MoneyState, _ selection: MoneySelection, size: HelmWidgetSize) -> some View {
        let frame: CGSize = switch size {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .large: CGSize(width: 364, height: 382)
        case .extraLarge: CGSize(width: 364, height: 594)
        case .wide: CGSize(width: 540, height: 260)
        }
        return MoneyWidgetContent(state: state, selection: selection, now: now, size: size)
            .padding(16)
            .frame(width: frame.width, height: frame.height)
            .background(PulseInk.background)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func write(_ view: some View, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage, "nothing rendered for \(url.lastPathComponent)")
        try XCTUnwrap(image.pngData()).write(to: url)
    }
}
