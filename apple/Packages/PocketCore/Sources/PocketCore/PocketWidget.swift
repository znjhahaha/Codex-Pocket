import Foundation

/// PocketWidget.kt: the fenced `pocket_ui` blocks a reply may carry, drawn as a small interactive card (chart, panel,
/// form, animation, compare or web) whose values can be adopted into the draft.
public enum PocketWidget {
    /// Told to the computer, so replies may carry one. Kept as Android writes it: the computer reads it as it is.
    public static let hint = "[Pocket UI] When useful, add one fenced pocket_ui JSON block after a readable answer. Use the user's language for all labels. Choose one format:\n{\"title\":\"…\",\"type\":\"chart\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n{\"title\":\"…\",\"type\":\"panel\",\"sample\":\"{x}\",\"fields\":[{\"label\":\"x\",\"type\":\"slider\",\"min\":0,\"max\":100,\"value\":42}]}\nform and compare use fields too (choice with options:[\"A\",\"B\"], switch, text); animation uses sample text with built-in fade and speed controls; web uses a self-contained html string without network access."
    /// How long the animation widget's text takes to fade in by default, and the bounds its controls keep it in.
    public static let inkMillis = 300
    /// The kinds a widget may be, and how long its block may be.
    public static let types = ["chart", "panel", "form", "animation", "compare", "web"]
    public static let maxCode = 96_000

    /// A widget as its block says it is, or none where the block is not one the phone draws.
    public static func parse(_ code: String) -> WidgetSpec? {
        let length = code.utf16.count
        guard length >= 2, length <= maxCode, let raw = try? JSON(text: code), case .object = raw else { return nil }
        let type = text(raw, "type")
        guard types.contains(type), text(raw, "version", "1") == "1" else { return nil }
        let title = text(raw, "title")
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf16.count <= 100 else { return nil }
        var fields: [WidgetField] = []
        for item in raw["fields"].array {
            guard case .object = item else { return nil }
            let name = text(item, "label")
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 60 else { return nil }
            var options: [String] = []
            for option in item["options"].array {
                guard let content = primitive(option) else { return nil }
                options.append(cut(String(content), 100))
            }
            guard let low = Int(text(item, "min", "0")), let high = Int(text(item, "max", "100")),
                  (-100_000...99_999).contains(low), high >= low + 1, high <= 100_000 else { return nil }
            let kind = text(item, "type")
            let initial: String
            switch kind {
            case "slider":
                guard let value = Int(text(item, "value", String(low))) else { return nil }
                initial = String(Swift.min(Swift.max(value, low), high))
            case "switch":
                initial = flag(item, "value") ? "true" : "false"
            case "choice":
                guard (2...8).contains(options.count), Set(options).count == options.count else { return nil }
                let value = text(item, "value")
                initial = options.contains(value) ? value : options[0]
            case "text":
                initial = cut(text(item, "value"), 512)
            default:
                return nil
            }
            fields.append(WidgetField(name: name, kind: kind, initial: initial, min: low, max: high, options: options))
        }
        var series: [WidgetSeries] = []
        for group in raw["series"].array {
            guard case .object = group else { return nil }
            var values: [Float] = []
            for number in group["values"].array {
                guard let content = primitive(number), let value = Float(content), value.isFinite, abs(value) < 1e15 else { return nil }
                values.append(value)
            }
            guard (1...128).contains(values.count) else { return nil }
            let label = text(group, "label")
            guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            series.append(WidgetSeries(label: label, values: values))
        }
        var images: [String] = []
        for image in raw["images"].array {
            guard let content = primitive(image), content.hasPrefix("data:image/") else { return nil }
            images.append(content)
        }
        let sample = cut(text(raw, "sample", title), 1024)
        let html = text(raw, "html")
        switch type {
        case "animation":
            if fields.isEmpty {
                fields.append(WidgetField(name: "渐显时长", kind: "slider", initial: String(inkMillis), min: 40, max: 600, options: []))
                fields.append(WidgetField(name: "输出速度", kind: "slider", initial: "42", min: 5, max: 120, options: []))
            }
        case "chart":
            guard (1...8).contains(series.count) else { return nil }
            fields.append(WidgetField(name: "数据系列", kind: "choice", initial: series[0].label, min: 0, max: 100, options: series.map(\.label)))
        case "compare":
            guard images.count == 2 || fields.contains(where: { $0.kind == "choice" }) else { return nil }
        case "web":
            guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        default:
            guard !fields.isEmpty else { return nil }
        }
        guard fields.count <= 12, Set(fields.map(\.name)).count == fields.count else { return nil }
        return WidgetSpec(type: type, title: title, fields: fields, sample: sample, series: series, html: html, images: images)
    }

    /// A value of a JSON primitive as Kotlin's `content` reads it: a string as itself, anything else as it is written.
    /// None for an array or an object, which have no content.
    private static func primitive(_ value: JSON) -> String? {
        switch value {
        case .string(let text): return text
        case .integer(let number): return String(number)
        case .unsigned(let number): return String(number)
        case .number(let number): return String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return "null"
        case .array, .object: return nil
        }
    }

    /// The first `limit` units of a string as Kotlin's `take(limit)` counts them: UTF-16 code units.
    private static func cut(_ text: String, _ limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        return String(decoding: Array(text.utf16.prefix(limit)), as: UTF16.self)
    }

    /// A field of an object as Kotlin's `string(key, fallback)` reads it: a primitive's content, else the fallback.
    private static func text(_ raw: JSON, _ key: String, _ fallback: String = "") -> String {
        let value = raw[key]
        if case .null = value { return fallback }
        return primitive(value) ?? fallback
    }

    /// A field of an object as Kotlin's `flag(key, fallback)` reads it: a boolean, or a string that says one.
    private static func flag(_ raw: JSON, _ key: String, _ fallback: Bool = false) -> Bool {
        switch raw[key] {
        case .bool(let value): return value
        case .string(let value): return value == "true" ? true : value == "false" ? false : fallback
        default: return fallback
        }
    }
}

/// One control of a widget: its label, what kind of control it is, what it starts at and, for a slider, its bounds; for
/// a choice, the options it takes.
public struct WidgetField: Codable, Hashable, Sendable {
    public var name: String
    public var kind: String
    public var initial: String
    public var min: Int
    public var max: Int
    public var options: [String]

    public init(name: String, kind: String, initial: String, min: Int = 0, max: Int = 100, options: [String] = []) {
        self.name = name; self.kind = kind; self.initial = initial; self.min = min; self.max = max; self.options = options
    }
}

/// One line of a chart: what it is called and the numbers it stands for.
public struct WidgetSeries: Codable, Hashable, Sendable {
    public var label: String
    public var values: [Float]

    public init(label: String, values: [Float]) { self.label = label; self.values = values }
}

/// A widget a `pocket_ui` block describes.
public struct WidgetSpec: Codable, Hashable, Sendable {
    public var type: String
    public var title: String
    public var fields: [WidgetField]
    public var sample: String
    public var series: [WidgetSeries]
    public var html: String
    public var images: [String]

    public init(type: String, title: String, fields: [WidgetField] = [], sample: String = "", series: [WidgetSeries] = [], html: String = "", images: [String] = []) {
        self.type = type; self.title = title; self.fields = fields; self.sample = sample
        self.series = series; self.html = html; self.images = images
    }

    /// The values the controls stand at: those saved for this widget, where the control still takes them, else what each
    /// starts at. A slider is kept within its bounds and a choice among its options.
    public func values(stored: [String: String]?) -> [String: String] {
        var result: [String: String] = [:]
        for field in fields {
            let saved = stored?[field.name] ?? field.initial
            switch field.kind {
            case "slider":
                if let number = Int(saved) { result[field.name] = String(Swift.min(Swift.max(number, field.min), field.max)) }
                else { result[field.name] = field.initial }
            case "choice":
                result[field.name] = field.options.contains(saved) ? saved : field.initial
            default:
                result[field.name] = saved
            }
        }
        return result
    }

    /// What is adopted into the draft: the title, each control with its value in the controls' own order, and the line
    /// of the chart that is shown.
    public func caption(_ values: [String: String]) -> String {
        var lines = [title]
        for field in fields { lines.append("\(field.name): \(values[field.name] ?? field.initial)") }
        if let label = values["数据系列"] {
            for line in series.filter({ $0.label == label }) { lines.append(line.values.map(\.description).joined(separator: ", ")) }
        }
        return lines.joined(separator: "\n")
    }
}

/// Whose widget a card is: where the conversation's projects are kept, which conversation and which message, and where
/// what the reader adopts goes.
public struct WidgetOwner {
    public var location: String
    public var thread: ThreadKey
    public var message: String
    public var adopt: (String) -> Void

    public init(location: String, thread: ThreadKey, message: String, adopt: @escaping (String) -> Void = { _ in }) {
        self.location = location; self.thread = thread; self.message = message; self.adopt = adopt
    }

    /// What the values of the widget at `index` of the message are saved under.
    public func key(_ index: Int) -> String {
        let parts: [JSON] = [.string(location), .string(thread.encoded), .string(message), .string(String(index))]
        return (try? JSON.array(parts).encoded()) ?? "[]"
    }
}
