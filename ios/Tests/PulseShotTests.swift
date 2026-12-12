import SwiftUI
import XCTest
@testable import Helm

/// Renders the widget's real views to PNGs, for a look without placing a widget. Skipped unless
/// `TEST_RUNNER_PULSE_SHOTS` names a folder. Fictional names only.
@MainActor
final class PulseShotTests: XCTestCase {
    private let now = HelmTime.instant("2026-12-07T17:41:00Z")!

    private var states: [(String, PulseState)] {
        let failing = PulseFailing(names: ["backup", "capture"], detail: "failed: volume absent",
                                   since: now.addingTimeInterval(-40 * 60), routineNames: ["backup", "capture"])
        return [
            ("green", .healthy(receivedAt: now.addingTimeInterval(-3 * 60))),
            ("red", .failing(failing, receivedAt: now.addingTimeInterval(-60))),
            ("red-one", .failing(PulseFailing(names: ["capture"], detail: "exited 1", since: nil, routineNames: ["capture"]),
                                 receivedAt: now.addingTimeInterval(-60))),
            ("stale", .stale(last: .init(failing: failing, at: now.addingTimeInterval(-34 * 60)))),
            ("no-answer", .unreachable(timedOut: true, last: .init(failing: nil, at: now.addingTimeInterval(-29 * 60)))),
            ("rejected", .rejected),
            ("signed-out", .signedOut),
        ]
    }

    func testRenderShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["PULSE_SHOTS"] else {
            throw XCTSkip("set TEST_RUNNER_PULSE_SHOTS to a folder to render the widget")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, state) in states {
            try write(smallPair(state), to: folder.appendingPathComponent("small-\(name).png"))
            try write(circular(state), to: folder.appendingPathComponent("circular-\(name).png"))
            try write(large(state), to: folder.appendingPathComponent("large-\(name).png"))
        }
    }

    /// The small widget in light and in dark, side by side, at its iPhone Pro Max size.
    private func smallPair(_ state: PulseState) -> some View {
        HStack(spacing: 24) {
            small(state).environment(\.colorScheme, .light)
            small(state).environment(\.colorScheme, .dark)
        }
        .padding(24)
        .background(Color(white: 0.55))
    }

    private func small(_ state: PulseState) -> some View {
        PulseWidgetContent(state: state, now: now, circular: false)
            .padding(16)
            .frame(width: 170, height: 170)
            .background(PulseInk.background)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// The Large widget, drawing the small face bigger.
    private func large(_ state: PulseState) -> some View {
        PulseWidgetContent(state: state, now: now, circular: false, size: .large)
            .padding(16)
            .frame(width: 364, height: 382)
            .background(PulseInk.background)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, .dark)
            .padding(24)
            .background(Color(white: 0.55))
    }

    /// The Lock Screen circle on a dark wallpaper, with the system's translucent disc drawn in.
    private func circular(_ state: PulseState) -> some View {
        ZStack {
            Circle().fill(.white.opacity(0.18))
            PulseWidgetContent(state: state, now: now, circular: true)
        }
        .frame(width: 76, height: 76)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(28)
        .background(LinearGradient(colors: [Color(red: 0.12, green: 0.15, blue: 0.24), Color(red: 0.05, green: 0.06, blue: 0.09)],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func write(_ view: some View, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage, "nothing rendered for \(url.lastPathComponent)")
        try XCTUnwrap(image.pngData()).write(to: url)
    }
}
