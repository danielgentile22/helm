import SwiftUI

/// The shared loading, error, signed-out and content states (spec 1.5).
struct LoadView<Value, Content: View>: View {
    let resource: Resource<Value>
    @ViewBuilder var content: (Value) -> Content
    @Environment(AppModel.self) private var app

    var body: some View {
        if let value = resource.value {
            VStack(alignment: .leading, spacing: 8) {
                if let error = resource.error, !error.isTokenRejected {
                    Notice(text: "Could not refresh. \(error.message)")
                }
                content(value)
            }
        } else if let error = resource.error {
            if error.isTokenRejected {
                TokenRejectedCard()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(error.message).font(.helmBody).foregroundStyle(Palette.bad)
                    Button("Try again") { Task { await resource.retry() } }
                        .buttonStyle(.helm)
                }
                .card()
            }
        } else if resource.showSkeleton {
            Skeleton()
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

struct Skeleton: View {
    var body: some View {
        VStack(spacing: 8) {
            ForEach(0 ..< 3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 10)
                    .fill(Palette.surface)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line, lineWidth: 1))
                    .frame(height: 56)
            }
        }
        .accessibilityLabel("Loading")
    }
}

struct TokenRejectedCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Token rejected").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
            Text("The app token was refused. Paste new setup text.").font(.helmBody).foregroundStyle(Palette.dim)
            Button("Paste new setup text") { app.tokenWasRejected() }
                .buttonStyle(.helmPrimary)
        }
        .card()
    }
}
