import SwiftUI
import WidgetKit

/// The widget sizes Helm's widgets come in on the Home Screen. `wide` is iPad's Extra Large.
enum HelmWidgetSize: Sendable {
    case small, medium, large, extraLarge, wide

    init(_ family: WidgetFamily) {
        switch family {
        case .systemMedium: self = .medium
        case .systemLarge: self = .large
        case .systemExtraLargePortrait: self = .extraLarge
        case .systemExtraLarge: self = .wide
        default: self = .small
        }
    }

    /// Every Home Screen family, in gallery order.
    static let homeFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLargePortrait, .systemExtraLarge]
}

/// Draws a face designed for a smaller widget bigger, in proportion: the content is laid out at
/// `base` (its design size, inside the margins) stretched to the widget's shape, then scaled up to
/// fill. Faces drawn this way are designed near 200 points, so a Large widget reads at about 1.7
/// times; scaling the 138-point small face to 2.4 times made the mono labels shout.
struct ScaledFace<Content: View>: View {
    var base: CGSize
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            let s = max(0.01, min(geo.size.width / base.width, geo.size.height / base.height))
            content
                .frame(width: geo.size.width / s, height: geo.size.height / s)
                .scaleEffect(s, anchor: .topLeading)
        }
    }

    /// The Small widget's content area on an iPhone Pro Max (170 points less 16 of margin a side).
    static var small: CGSize { CGSize(width: 138, height: 138) }
    /// The Medium widget's content area.
    static var medium: CGSize { CGSize(width: 332, height: 138) }
}
