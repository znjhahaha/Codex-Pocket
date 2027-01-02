import SwiftUI
import UIKit
import WebKit
import PocketCore

/// The values a widget's controls were left at, kept as Android keeps them in SharedPreferences("pocket-widgets"): one
/// JSON object of name to value under the widget's key.
enum PocketWidgetStore {
    static let name = "pocket-widgets"

    static func read(_ key: String) -> [String: String]? {
        guard let stored = UserDefaults.standard.dictionary(forKey: name)?[key] as? String,
              let raw = try? JSON(text: stored), case .object = raw else { return nil }
        var result: [String: String] = [:]
        for (name, value) in raw.object { result[name] = value.string }
        return result
    }

    static func write(_ key: String, values: [String: String]) {
        var all = (UserDefaults.standard.dictionary(forKey: name) as? [String: String]) ?? [:]
        all[key] = (try? JSON.object(values.mapValues { JSON.string($0) }).encoded()) ?? "{}"
        UserDefaults.standard.set(all, forKey: name)
    }
}

/// PocketWidget.kt: a `pocket_ui` block drawn as a card the reader can work with. What they set is kept per widget, and
/// can be adopted into the draft.
struct PocketWidgetCard: View {
    let owner: WidgetOwner
    let index: Int
    let spec: WidgetSpec
    @State private var values: [String: String]
    @State private var web = false
    @State private var applied = false

    init(owner: WidgetOwner, index: Int, spec: WidgetSpec) {
        self.owner = owner; self.index = index; self.spec = spec
        _values = State(initialValue: spec.values(stored: PocketWidgetStore.read(owner.key(index))))
    }

    private var id: String { owner.key(index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(spec.title).pocketText(PType.title)
            content
            ForEach(spec.fields, id: \.name) { field in fieldView(field) }
            Button { owner.adopt(spec.caption(values)); applied = true } label: {
                Text(applied ? "已加入草稿" : "采用")
            }.buttonStyle(PocketButtonStyle(kind: .primary)).disabled(applied)
                .accessibilityIdentifier("pocket-widget-adopt")
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .pocketPanel()
        .accessibilityIdentifier("pocket-widget:" + spec.type)
        .onChange(of: values) { _, _ in applied = false }
        .onChange(of: spec) { _, next in
            values = next.values(stored: PocketWidgetStore.read(id)); applied = false
        }
        .pocketSheet(isPresented: $web, fraction: 0.9) {
            NavigationStack {
                WidgetWebView(html: spec.html).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pocketNavigation(title: spec.title)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch spec.type {
        case "chart":
            if let series = spec.series.first(where: { $0.label == values["数据系列"] }) { WidgetChart(data: series.values) }
        case "web":
            Button("打开独立预览") { web = true }.buttonStyle(PocketButtonStyle(kind: .ghost))
                .accessibilityIdentifier("pocket-widget-web")
        case "compare":
            if spec.images.count == 2 {
                let pair = spec.images.compactMap(Self.picture)
                if pair.count == 2 { WidgetCompare(first: pair[0], second: pair[1]) }
                else { Text("图片不可用").pocketText(PType.body) }
            } else {
                Text(spec.fields.map { values[$0.name] ?? $0.initial }.joined(separator: " · ")).pocketText(PType.body)
            }
        case "animation":
            WidgetDemoText(sample: spec.sample, params: spec.fields.compactMap { Int(values[$0.name] ?? $0.initial) })
        default:
            Text(spec.fields.reduce(spec.sample) { text, field in
                text.replacingOccurrences(of: "{\(field.name)}", with: values[field.name] ?? field.initial)
            }).pocketText(PType.body)
        }
    }

    private static func picture(_ image: String) -> UIImage? {
        guard let comma = image.firstIndex(of: ",") else { return nil }
        guard let data = Data(base64Encoded: String(image[image.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    private func set(_ field: WidgetField, _ next: String) {
        values[field.name] = String(next.prefix(512))
        PocketWidgetStore.write(id, values: values)
    }

    @ViewBuilder private func fieldView(_ field: WidgetField) -> some View {
        let value = values[field.name] ?? field.initial
        switch field.kind {
        case "switch":
            Toggle(isOn: Binding(get: { (values[field.name] ?? field.initial) == "true" }, set: { set(field, $0 ? "true" : "false") })) {
                Text(field.name).pocketText(PType.body)
            }.toggleStyle(PocketToggleStyle())
        case "text":
            TextField(field.name, text: Binding(get: { values[field.name] ?? field.initial }, set: { set(field, $0) }))
                .pocketTextField().accessibilityLabel(field.name)
        case "choice":
            VStack(alignment: .leading, spacing: 2) {
                Text(field.name).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(field.options, id: \.self) { option in
                            WidgetPill(title: option, on: option == value) { set(field, option) }
                        }
                    }
                }
            }
        case "slider":
            let unit = field.name == "渐显时长" ? " ms" : field.name == "输出速度" ? " 字/秒" : ""
            VStack(alignment: .leading, spacing: 0) {
                Text(field.name + "  " + value + unit).pocketText(PType.bodySmall)
                PocketRangeSlider(value: (Double(Int(value) ?? field.min) - Double(field.min)) / Double(Swift.max(1, field.max - field.min)), label: field.name) { fraction in
                    let next = field.min + Int((fraction * Double(field.max - field.min)).rounded())
                    set(field, String(Swift.min(Swift.max(next, field.min), field.max)))
                }
            }
        default:
            EmptyView()
        }
    }
}

/// PocketPill: one option of a choice, filled with the accent while it is the one chosen.
private struct WidgetPill: View {
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).pocketText(PType.labelSmall).lineLimit(1)
                .foregroundStyle(on ? PColor.onAccentSoft : PColor.ink)
                .padding(.horizontal, 12).frame(height: 34)
                .background(on ? PColor.accentSoft : PColor.fill, in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle()).accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// PocketRange: a thin track the reader taps or drags along, from 0 to 1.
private struct PocketRangeSlider: View {
    let value: Double
    let label: String
    let set: (Double) -> Void

    var body: some View {
        let clamped = Swift.min(1, Swift.max(0, value))
        GeometryReader { geometry in
            Canvas { context, size in
                let y = size.height / 2
                var base = Path(); base.move(to: CGPoint(x: 0, y: y)); base.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(base, with: .color(PColor.fillStrong), style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                let x = size.width * clamped
                var ink = Path(); ink.move(to: CGPoint(x: 0, y: y)); ink.addLine(to: CGPoint(x: x, y: y))
                context.stroke(ink, with: .color(PColor.solid), style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                context.fill(Path(ellipseIn: CGRect(x: x - 8, y: y - 8, width: 16, height: 16)), with: .color(PColor.solid))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard geometry.size.width > 0 else { return }
                set(Swift.min(1, Swift.max(0, drag.location.x / geometry.size.width)))
            })
        }
        .frame(height: 38)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((clamped * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(Swift.min(1, Swift.max(0, clamped + 0.05)))
            case .decrement: set(Swift.min(1, Swift.max(0, clamped - 0.05)))
            @unknown default: break
            }
        }
    }
}

/// The chart of a widget: the line chosen, one bar per number, the bar touched named above it and the width zoomed by
/// the range under it.
private struct WidgetChart: View {
    let data: [Float]
    @State private var selected = 0
    @State private var zoom: Double = 0
    init(data: [Float]) { self.data = data }

    var body: some View {
        let current = Swift.min(Swift.max(selected, 0), Swift.max(0, data.count - 1))
        let width = CGFloat(Swift.max(300, data.count * 22)) * (1 + CGFloat(zoom) * 2)
        VStack(alignment: .leading, spacing: 6) {
            Text("#\(current + 1)    " + (data.isEmpty ? "" : String(describing: data[current]))).pocketText(PType.bodySmall)
            ScrollView(.horizontal, showsIndicators: false) {
                Canvas { context, size in
                    guard !data.isEmpty else { return }
                    let low = Swift.min(0, data.min() ?? 0)
                    let span = Swift.max(Float(0.000001), Swift.max(0, data.max() ?? 0) - low)
                    let step = size.width / CGFloat(data.count)
                    let base = size.height * CGFloat(1 + low / span)
                    for (index, number) in data.enumerated() {
                        let x = step * (CGFloat(index) + 0.5)
                        var bar = Path()
                        bar.move(to: CGPoint(x: x, y: base))
                        bar.addLine(to: CGPoint(x: x, y: base - CGFloat(number / span) * size.height))
                        context.stroke(bar, with: .color(PColor.solid.opacity(index == current ? 1 : 0.4)), style: StrokeStyle(lineWidth: step * 0.68, lineCap: .butt))
                    }
                }
                .frame(width: width, height: 132)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard !data.isEmpty, width > 0 else { return }
                    selected = Swift.min(Swift.max(Int(tap.location.x / width * CGFloat(data.count)), 0), data.count - 1)
                })
            }
            PocketRangeSlider(value: zoom, label: "缩放") { zoom = $0 }
        }
        .onChange(of: data) { _, _ in selected = 0 }
        .accessibilityIdentifier("pocket-widget-chart")
    }
}

/// DemoText: the sample written out letter by letter, each letter coming to full ink after the fade in, at the speed
/// the controls ask for. With motion off the whole text is shown at once and the controls rest.
private struct WidgetDemoText: View {
    let sample: String
    let params: [Int]
    @State private var playing = false
    @State private var elapsed: Int64 = 0
    private var motion = PocketMotionPolicy()
    init(sample: String, params: [Int]) { self.sample = sample; self.params = params }

    private var duration: Int { Swift.min(Swift.max(params.first ?? PocketWidget.inkMillis, 40), 2000) }
    private var speed: Int { Swift.min(Swift.max(params.count > 1 ? params[1] : 42, 1), 200) }
    private var total: Int64 { Int64(sample.utf16.count) * 1000 / Int64(speed) + Int64(duration) }

    private struct PlayKey: Equatable { let playing: Bool; let allowed: Bool; let duration: Int; let speed: Int }
    private var key: PlayKey { PlayKey(playing: playing, allowed: motion.allowed, duration: duration, speed: speed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(inkText).pocketText(PType.body)
            HStack(spacing: 16) {
                Button(playing ? "暂停" : "播放") {
                    if elapsed >= total { elapsed = 0 }
                    playing.toggle()
                }.font(PFont.label).frame(minHeight: 40).disabled(!motion.allowed)
                    .accessibilityIdentifier("pocket-widget-play")
                Button("重新播放") { elapsed = 1; playing = true }
                    .font(PFont.label).frame(minHeight: 40).disabled(!motion.allowed)
                    .accessibilityIdentifier("pocket-widget-replay")
            }
        }
        .task(id: key) { await run() }
    }

    private var inkText: AttributedString {
        var result = AttributedString()
        let active = motion.allowed && elapsed > 0
        var offset = 0
        for character in sample {
            var piece = AttributedString(String(character))
            if active {
                let age = elapsed - Int64(offset) * 1000 / Int64(speed)
                let opacity = age < 0 ? 0 : Self.inkOpacity(age, duration)
                piece.foregroundColor = PColor.ink.opacity(opacity)
            }
            result.append(piece)
            offset += character.utf16.count
        }
        return result
    }

    /// PocketMotion.inkOpacity: the letter's ink comes in over `duration`, eased at both ends.
    private static func inkOpacity(_ age: Int64, _ duration: Int) -> Double {
        let t = Swift.min(1, Swift.max(0, Double(age) / Double(Swift.max(1, duration))))
        return 0.04 + 0.96 * t * t * (3 - 2 * t)
    }

    private static func now() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

    private func run() async {
        guard playing, motion.allowed else { return }
        var previous = Self.now()
        while elapsed < total, !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            let current = Self.now()
            elapsed += current - previous
            previous = current
        }
        if !Task.isCancelled { playing = false }
    }
}

/// PictureCompare: two pictures of the same frame with a split the reader moves, the first on the left and the second
/// on the right, or the two side by side where their frames do not match.
private struct WidgetCompare: View {
    let first: UIImage
    let second: UIImage
    @State private var side = false
    @State private var split: Double = 0.5
    init(first: UIImage, second: UIImage) { self.first = first; self.second = second }

    private var matches: Bool { first.size == second.size }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if matches {
                HStack(spacing: 6) {
                    WidgetPill(title: "拖动对比", on: !side) { side = false }
                    WidgetPill(title: "并排查看", on: side) { side = true }
                }
            } else {
                Text("画面未对齐，已并排显示").pocketText(PType.bodySmall)
            }
            HStack {
                Text("修改前").pocketText(PType.labelSmall)
                Spacer(minLength: 0)
                Text("当前").pocketText(PType.labelSmall)
            }
            Canvas { context, size in
                let width = size.width, height = size.height
                guard width > 0, height > 0 else { return }
                let w = side ? width / 2 : width
                func frame(_ image: UIImage, left: CGFloat, cut: CGFloat) {
                    let iw = image.size.width, ih = image.size.height
                    guard iw > 0, ih > 0, cut > left else { return }
                    let scale = Swift.min(w / iw, height / ih)
                    let rect = CGRect(x: left + w / 2 - iw * scale / 2, y: height / 2 - ih * scale / 2, width: iw * scale, height: ih * scale)
                    context.drawLayer { layer in
                        layer.clip(to: Path(CGRect(x: left, y: 0, width: cut - left, height: height)))
                        layer.draw(layer.resolve(Image(uiImage: image)), in: rect)
                    }
                }
                frame(second, left: side ? w : 0, cut: width)
                frame(first, left: 0, cut: side ? w : width * CGFloat(split))
                let x = side ? w : CGFloat(split) * width
                var line = Path(); line.move(to: CGPoint(x: x, y: 0)); line.addLine(to: CGPoint(x: x, y: height))
                context.stroke(line, with: .color(PColor.surface), style: StrokeStyle(lineWidth: width * 0.010))
                context.stroke(line, with: .color(PColor.accent), style: StrokeStyle(lineWidth: width * 0.005))
            }
            .aspectRatio(1 / 1.1, contentMode: .fit).frame(maxWidth: .infinity)
            .background(PColor.surface).clipShape(RoundedRectangle(cornerRadius: 12))
            if !side { PocketRangeSlider(value: split, label: "分割线") { split = $0 } }
        }
        .onChange(of: matches, initial: true) { _, aligned in side = !aligned }
    }
}

/// PSpinner: a short arc that turns while a widget block is still being written.
struct WidgetSpinner: View {
    private var motion = PocketMotionPolicy()
    @State private var turn = false
    var body: some View {
        let arc = Circle().trim(from: 0, to: 0.75).stroke(PColor.inkMuted, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 16, height: 16)
        Group {
            if motion.allowed {
                arc.rotationEffect(.degrees(turn ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turn)
                    .onAppear { turn = true }
            } else { arc }
        }.frame(maxWidth: .infinity, minHeight: 32).accessibilityLabel("正在生成").accessibilityIdentifier("pocket-widget-waiting")
    }
}

/// A web widget runs in its own view with no network and no way out: the page's policy allows only its own inline style,
/// script and data pictures, and every other navigation is refused.
private struct WidgetWebView: UIViewRepresentable {
    let html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = false
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .other && !loaded { loaded = true; decisionHandler(.allow) }
            else { decisionHandler(.cancel) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        let policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'\">"
        view.loadHTMLString(policy + html, baseURL: nil)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
