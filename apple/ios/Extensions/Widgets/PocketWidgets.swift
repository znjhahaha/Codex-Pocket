import SwiftUI
import WidgetKit
import AppIntents
import PocketCore

struct StashEntry: TimelineEntry {
    var date: Date
    var notes: [StashNote]
    var available: Bool
}
struct StashProvider: TimelineProvider {
    func placeholder(in context: Context) -> StashEntry { StashEntry(date: Date(), notes: [], available: true) }
    func getSnapshot(in context: Context, completion: @escaping (StashEntry) -> Void) { Task { completion(await load()) } }
    func getTimeline(in context: Context, completion: @escaping (WidgetKit.Timeline<StashEntry>) -> Void) {
        Task { let entry = await load(); completion(WidgetKit.Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(900)))) }
    }
    private func load() async -> StashEntry {
        do { let store = try AppStorageLocation.store(); let notes = try await store.notes().filter { !$0.done }; return StashEntry(date: Date(), notes: Array(notes.prefix(3)), available: true) }
        catch { return StashEntry(date: Date(), notes: [], available: false) }
    }
}
struct StashWidgetView: View {
    var entry: StashEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Label("灵感", systemImage: "lightbulb").font(.headline); Spacer(); Link(destination: URL(string: "codexpocket://capture")!) { Image(systemName: "plus.circle.fill").font(.title2) } }
            if !entry.available { Text("打开 Pocket 读取灵感").font(.caption).foregroundStyle(.secondary) }
            else if entry.notes.isEmpty { Link("记下一个新想法", destination: URL(string: "codexpocket://capture")!).font(.subheadline) }
            else {
                ForEach(entry.notes.prefix(family == .systemSmall ? 2 : 3)) { note in
                    HStack(spacing: 7) {
                        if let task = note.tasks.first(where: { !$0.done }) { Button(intent: CompleteStashTaskIntent(noteID: note.id, words: task.words)) { Image(systemName: "square").font(.body) }.buttonStyle(.plain) }
                        Link(destination: URL(string: "codexpocket://stash/\(note.id)")!) { Text(note.title).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                    }.privacySensitive()
                }
            }
            Spacer(minLength: 0)
        }.tint(Color(red: 0.44, green: 0.34, blue: 0.55)).containerBackground(.background, for: .widget)
    }
}
struct StashInboxWidget: Widget {
    let kind = "dev.codexpocket.stash.inbox"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashProvider()) { entry in StashWidgetView(entry: entry) }
            .configurationDisplayName("灵感收件箱").description("记下想法，查看最近的灵感和待办。").supportedFamilies([.systemSmall, .systemMedium])
    }
}
struct PocketCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.codexpocket.stash.capture") {
            ControlWidgetButton(action: OpenPocketIntent(target: .capture)) { Label("记一条灵感", systemImage: "lightbulb") }
        }.displayName("记一条灵感").description("打开 Pocket，马上记下一个想法。")
    }
}
@main struct PocketWidgets: WidgetBundle {
    var body: some Widget { StashInboxWidget(); PocketCaptureControl() }
}
