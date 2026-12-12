import SwiftUI
import XCTest
@testable import Helm

/// Renders Money and Pulse at every Home Screen size, on iPhone Pro Max and iPad mini canvases,
/// dark and light, one PNG each (3× points), for a design review. Skipped unless
/// `TEST_RUNNER_ALL_SHOTS` names a folder. Fictional balances and names only.
@MainActor
final class AllSizesShotTests: XCTestCase {
    private let now = HelmTime.instant("2026-12-07T17:41:00Z")!

    /// Widget canvases in points. iPad mini's Small is inferred from its 260×120 Medium; its Extra
    /// Large portrait shows only in the Today View; `wide` is its Home Screen Extra Large.
    private func canvas(_ size: HelmWidgetSize, pad: Bool) -> CGSize? {
        switch (size, pad) {
        case (.small, false): CGSize(width: 170, height: 170)
        case (.medium, false): CGSize(width: 364, height: 170)
        case (.large, false): CGSize(width: 364, height: 382)
        case (.extraLarge, false): CGSize(width: 364, height: 594)
        case (.wide, false): nil
        case (.small, true): CGSize(width: 120, height: 120)
        case (.medium, true): CGSize(width: 260, height: 120)
        case (.large, true): CGSize(width: 260, height: 260)
        case (.extraLarge, true): CGSize(width: 260, height: 400)
        case (.wide, true): CGSize(width: 540, height: 260)
        }
    }

    func testRenderShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["ALL_SHOTS"] else {
            throw XCTSkip("set TEST_RUNNER_ALL_SHOTS to a folder to render every widget size")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fresh = MoneyAnswer.sample(now: now)
        let money: [(String, MoneySelection)] = [
            ("net", MoneySelection()),
            ("card", MoneySelection(accountIDs: ["sample-card"])),
            ("three", MoneySelection(accountIDs: ["sample-checking", "sample-savings", "sample-card"])),
        ]
        let failing = PulseFailing(names: ["backup", "capture"], detail: "failed: volume absent",
                                   since: now.addingTimeInterval(-40 * 60), routineNames: ["backup", "capture"])
        func failingNames(_ names: [String]) -> PulseState {
            .failing(PulseFailing(names: names, detail: "failed", since: now.addingTimeInterval(-2 * 86400), routineNames: names),
                     receivedAt: now.addingTimeInterval(-60))
        }
        let pulse: [(String, PulseState)] = [
            ("green", .healthy(receivedAt: now.addingTimeInterval(-3 * 60))),
            ("red", .failing(failing, receivedAt: now.addingTimeInterval(-60))),
            ("red-three", failingNames(["crash-watch", "keel-ci", "doctor"])),
            ("red-five", failingNames(["crash-watch", "keel-ci", "doctor", "backup", "capture"])),
        ]
        let sizes: [(String, HelmWidgetSize)] = [("small", .small), ("medium", .medium), ("large", .large),
                                                 ("extraLarge", .extraLarge), ("extraLargeWide", .wide)]
        for pad in [false, true] {
            for (sizeName, size) in sizes {
                guard let frame = canvas(size, pad: pad) else { continue }
                for scheme in [ColorScheme.dark, .light] {
                    let tail = "\(sizeName)-\(scheme == .dark ? "dark" : "light")"
                    let device = pad ? "ipad" : "iphone"
                    for (name, selection) in money {
                        try write(mat(MoneyWidgetContent(state: .answered(fresh), selection: selection, now: now, size: size),
                                      frame: frame, scheme: scheme, pad: pad),
                                  to: folder.appendingPathComponent("\(device)-money-\(name)-\(tail).png"))
                    }
                    for (name, state) in pulse {
                        try write(mat(PulseWidgetContent(state: state, now: now, circular: false, size: size),
                                      frame: frame, scheme: scheme, pad: pad),
                                  to: folder.appendingPathComponent("\(device)-pulse-\(name)-\(tail).png"))
                    }
                }
            }
        }
    }

    /// One widget with the system's content margins (16 points on iPhone, about 12 on an iPad
    /// mini, measured from a device screenshot), on a mid-gray mat.
    private func mat(_ content: some View, frame: CGSize, scheme: ColorScheme, pad: Bool) -> some View {
        content
            .padding(pad ? 12 : 16)
            .frame(width: frame.width, height: frame.height)
            .background(PulseInk.background)
            .clipShape(RoundedRectangle(cornerRadius: frame.width < 150 ? 18 : 24, style: .continuous))
            .environment(\.colorScheme, scheme)
            .padding(20)
            .background(Color(white: 0.5))
    }

    private func write(_ view: some View, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage, "nothing rendered for \(url.lastPathComponent)")
        try XCTUnwrap(image.pngData()).write(to: url)
    }
}
