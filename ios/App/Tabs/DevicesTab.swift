import SwiftUI

struct DevicesTab: View {
    let resource: Resource<DevicesResponse>

    var body: some View {
        NavigationStack {
            TabScreen(tab: .devices, refresh: { await resource.refresh() }) { _ in
                LoadView(resource: resource) { answer in
                    list(answer)
                }
            }
            .poll(resource, on: .devices)
        }
    }

    @ViewBuilder private func list(_ answer: DevicesResponse) -> some View {
        if let e = answer.tailnetError { Notice(text: "Online status is unavailable: \(e)") }
        if answer.devices.isEmpty, answer.tailnetError == nil {
            EmptyLine(text: "No device notes in the vault yet.")
        }
        ForEach(Array(answer.groups.enumerated()), id: \.element.title) { i, group in
            SectionHeader(title: group.title, first: i == 0 && answer.tailnetError == nil)
            ForEach(group.devices) { DeviceCard(device: $0) }
        }
    }
}

struct DeviceCard: View {
    let device: Device
    @State private var showDetails = false

    private var today: String { HelmTime.localDate(Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(device.title).font(.system(size: 14, weight: .semibold))
                    if let role = device.role { SubLine(text: role) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    if device.status != "in service" { Pill(text: device.status) }
                    if device.t3 == "host" { Pill(text: "T3 host", tone: .accent) }
                    if device.t3 == "client" { Pill(text: "T3 client") }
                }
            }
            if let presence = device.presence {
                HStack(spacing: 6) {
                    Dot(tone: presence.online ? .ok : .off, label: presence.online ? "online" : "offline")
                    Text(presence.online ? "online" : presence.lastSeen.map { "last seen \(HelmTime.age($0))" } ?? "offline")
                        .font(.helmSmall).foregroundStyle(Palette.faint)
                }
                .padding(.top, 6)
            }
            if let usage = device.usage {
                UsageMeters(usage: usage).padding(.top, 10)
            }
            if !device.problems.isEmpty {
                Notice(text: device.problems.joined(separator: "; ")).padding(.top, 4)
            }
            Button(showDetails ? "Hide details" : "Show details") {
                withAnimation(.easeOut(duration: 0.12)) { showDetails.toggle() }
            }
            .buttonStyle(.helmText)
            .padding(.leading, -8)
            .padding(.top, 2)
            if showDetails { details }
        }
        .card()
    }

    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(device.orderedSpecs, id: \.key) { row($0.key, $0.value) }
            row("purchased", device.purchased.map { HelmTime.shortDate($0, today: today) } ?? "unknown")
            row("warranty", warranty)
        }
        .font(.helmSmall)
    }

    private var warranty: String {
        guard let w = device.warrantyUntil else { return "unknown" }
        let d = HelmTime.shortDate(w, today: today)
        return w < today ? "expired \(d)" : "until \(d)"
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(Palette.faint).frame(width: 110, alignment: .leading)
            Text(value).foregroundStyle(Palette.dim)
        }
    }
}

/// CPU, GPU, memory and disk for the Mac the server runs on (spec 7.4).
struct UsageMeters: View {
    let usage: Usage

    private struct Series {
        var points: [(t: Date, v: Double?)]
        var tone: Tone
        var text: String
    }

    private var collecting: Bool { usage.history.count < 2 }

    private func busy(_ values: [(t: Date, v: Double?)]) -> Series {
        let latest = values.reversed().first { $0.v != nil }?.v ?? nil
        let tone: Tone = latest.map { $0 >= 0.9 ? .bad : $0 >= 0.7 ? .warn : .ok } ?? .ok
        return Series(points: values, tone: tone, text: latest.map { "\(Int(($0 * 100).rounded()))%" } ?? "measuring")
    }

    var body: some View {
        let cpu = busy(usage.history.map { ($0.at, $0.cpu) })
        let gpu: Series? = usage.history.contains { $0.gpu != nil } ? busy(usage.history.map { ($0.at, $0.gpu) }) : nil
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                head("CPU", cpu.text)
                if collecting {
                    Text("Collecting the first samples. The graph fills in over the next hour.")
                        .font(.helmSmall).foregroundStyle(Palette.faint).padding(.vertical, 8)
                } else {
                    HourChart(points: cpu.points, tone: cpu.tone)
                        .accessibilityLabel("CPU use over the last hour, now \(cpu.text)")
                }
            }
            if let gpu {
                VStack(alignment: .leading, spacing: 4) {
                    head("GPU", gpu.text)
                    if !collecting {
                        HourChart(points: gpu.points, tone: gpu.tone)
                            .accessibilityLabel("GPU use over the last hour, now \(gpu.text)")
                    }
                }
            }
            if let m = usage.memory {
                let tone: Tone = m.pressure == "critical" ? .bad : m.pressure == "warn" ? .warn : .ok
                let pressure = (m.pressure == nil || m.pressure == "normal") ? "" : ", pressure \(m.pressure!)"
                let text = "\(ByteText.gb(m.used, base: 1024)) of \(ByteText.gb(m.total, base: 1024))\(pressure)"
                VStack(alignment: .leading, spacing: 4) {
                    head("Memory", text)
                    if !collecting {
                        HourChart(points: usage.history.map { ($0.at, $0.memory.map { $0 / max(m.total, 1) }) }, tone: tone)
                            .accessibilityLabel("Memory use over the last hour, now \(text)")
                    }
                }
            }
            if !collecting {
                HStack {
                    Text("1 hour ago")
                    Spacer()
                    Text("now")
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint)
                .padding(.top, -6)
                .accessibilityHidden(true)
            }
            if let d = usage.disk {
                let share = d.used / max(d.total, 1)
                let tone: Tone = share >= 0.9 ? .bad : share >= 0.8 ? .warn : .ok
                VStack(alignment: .leading, spacing: 4) {
                    head("Disk", "\(ByteText.gb(d.used, base: 1000)) of \(ByteText.gb(d.total, base: 1000))")
                    GeometryReader { geo in
                        Capsule().fill(Palette.off)
                            .overlay(alignment: .leading) {
                                Capsule().fill(tone.color).frame(width: geo.size.width * min(1, share))
                            }
                    }
                    .frame(height: 6)
                    .accessibilityLabel("Disk used")
                    .accessibilityValue("\(Int((share * 100).rounded())) percent")
                }
            }
            let rest = [
                usage.load.map { l in "load \(String(format: "%.1f", l.one))" + (l.cpus.map { " on \($0) cores" } ?? "") },
                usage.booted.map { "up \(HelmTime.age($0).replacingOccurrences(of: " ago", with: ""))" },
            ].compactMap { $0 }
            if !rest.isEmpty {
                Text(rest.joined(separator: " · ")).font(.helmSmall).foregroundStyle(Palette.faint)
            }
        }
    }

    private func head(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.faint)
            Spacer()
            Text(value).foregroundStyle(Palette.ink)
        }
        .font(.helmSmall)
    }
}

/// One value from 0 to 1 over the last hour, a filled line; a null or a gap over 35 s breaks it.
struct HourChart: View {
    let points: [(t: Date, v: Double?)]
    let tone: Tone

    private var runs: [[(Double, Double)]] {
        guard let end = points.last?.t else { return [] }
        let start = end.addingTimeInterval(-3600)
        var out: [[(Double, Double)]] = []
        var run: [(Double, Double)] = []
        var last = Date.distantPast
        for p in points where p.t >= start {
            if p.v == nil || p.t.timeIntervalSince(last) > 35 {
                if !run.isEmpty { out.append(run) }
                run = []
            }
            if let v = p.v { run.append((p.t.timeIntervalSince(start) / 3600, min(1, max(0, v)))) }
            last = p.t
        }
        if !run.isEmpty { out.append(run) }
        return out
    }

    var body: some View {
        Canvas { ctx, size in
            var mid = Path()
            mid.move(to: CGPoint(x: 0, y: size.height / 2))
            mid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(mid, with: .color(Palette.line), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for run in runs {
                let pts = run.map { CGPoint(x: $0.0 * size.width, y: size.height - $0.1 * size.height) }
                guard let first = pts.first, let lastPoint = pts.last else { continue }
                var line = Path()
                line.addLines(pts)
                var area = Path()
                area.move(to: CGPoint(x: first.x, y: size.height))
                for point in pts { area.addLine(to: point) }
                area.addLine(to: CGPoint(x: lastPoint.x, y: size.height))
                area.closeSubpath()
                ctx.fill(area, with: .color(tone.color.opacity(0.18)))
                ctx.stroke(line, with: .color(tone.color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .frame(height: 40)
        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
