import SwiftUI
import UIKit
import PocketCore

/// The conversations of the second group: what the computer found for the words in the field, under the page's own filters (HomeContentMatches.kt).
func homeContentMatches(_ state: ContentSearchState?, search: String, archived: Bool, computerID: String, project: SessionsProject?) -> [ContentMatch] {
    guard let state, let query = ContentSearch.query(search), state.query == query, state.archived == archived else { return [] }
    return state.matches.filter {
        (computerID.isEmpty || $0.key.computer == computerID) &&
            (project == nil || ($0.key.computer == project?.computer && $0.cwd == project?.path))
    }
}

/// The line under a title: the project, then the words around the match with the match itself in the page's ink.
/// `hit.start` and `hit.end` count UTF-16 code units into `hit.snippet`, as the computer counted them in characters.
func homeContentLine(project: String, hit: ContentHit, ink: Color) -> AttributedString {
    var line = AttributedString()
    if !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { line += AttributedString(project + " · ") }
    let text = hit.snippet as NSString
    let start = min(max(hit.start, 0), text.length)
    let end = min(max(hit.end, start), text.length)
    line += AttributedString(text.substring(to: start))
    if end > start {
        var found = AttributedString(text.substring(with: NSRange(location: start, length: end - start)))
        found.foregroundColor = ink
        found.font = Font.custom(PocketFontFace.semibold.rawValue, size: PType.body.size, relativeTo: .body)
        line += found
    }
    line += AttributedString(text.substring(from: end))
    return line
}

/// The second group's label, in the manner of the sections above it; its mark turns while the computer is still reading.
struct HomeContentHeader: View {
    let count: Int
    let loading: Bool

    var body: some View {
        HStack(spacing: 8) {
            PocketGlyph(icon: "Search", size: 15).foregroundStyle(PColor.inkMuted)
            Text("内容匹配").font(PFont.label.weight(.semibold)).foregroundStyle(PColor.inkMuted).lineLimit(1)
            Text("\(count)").font(PFont.labelSmall).foregroundStyle(PColor.inkMuted.opacity(0.7)).frame(maxWidth: .infinity, alignment: .leading)
            if loading { QuietWorking().accessibilityIdentifier("home-content-loading") }
        }.padding(.horizontal, 12).padding(.top, 6).frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 10)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(loading ? "正在搜索对话内容" : "\(count) 个会话")
            .accessibilityIdentifier("home-group-content")
    }
}

/// A conversation in which something said matches: its title and time, then its project and the words found.
struct ContentHomeRow: View {
    let match: ContentMatch
    let onOpen: (ContentHit) -> Void

    var body: some View {
        if let hit = match.hits.first {
            let title = match.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "新对话" : match.title
            let relative = SessionsPresentation.relativeTime(homeContentUpdatedAt(match.updatedAt)) ?? ""
            let line = homeContentLine(project: SessionsPresentation.pathName(match.cwd), hit: hit, ink: PColor.ink)
            let more = match.hitCount - 1
            Button { onOpen(hit) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        // Found in another agent's conversation: it says whose, as its row in the list does.
                        if match.agent != CodingAgents.codex {
                            AgentTag(agent: match.agent, name: CodingAgents.displayName(match.agent))
                                .accessibilityIdentifier("home-content-agent-\(match.key.encoded)")
                        }
                        Text(title).font(PFont.body.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if more > 0 {
                            Text("+\(more)").font(PFont.labelSmall).foregroundStyle(PColor.inkMuted).lineLimit(1)
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(PColor.fillStrong, in: Capsule())
                                .accessibilityLabel("另有 \(more) 条消息匹配")
                                .accessibilityIdentifier("home-content-count-\(match.key.encoded)")
                        }
                        if !relative.isEmpty { Text(relative).font(PFont.labelSmall).foregroundStyle(PColor.inkMuted).lineLimit(1) }
                    }
                    Text(line).font(PFont.body).foregroundStyle(PColor.inkMuted).lineLimit(2)
                        .padding(.top, 3)
                        .accessibilityIdentifier("home-content-snippet-\(match.key.encoded)")
                }.padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(PocketRowButtonStyle())
                .contentShape(RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 10)
                .accessibilityIdentifier("home-content-\(match.key.encoded)")
        }
    }

    /// The computer's `updatedAt` may count seconds or milliseconds.
    private func homeContentUpdatedAt(_ value: Int64) -> Double {
        let millis = Double(value)
        return millis <= 0 ? 0 : millis < 100_000_000_000 ? millis * 1000 : millis
    }
}

/// The foot of the second group: the computer stopped before it had read everything, or has another page.
struct HomeContentMore: View {
    let truncated: Bool
    let loading: Bool
    let onMore: () -> Void

    var body: some View {
        Button(action: onMore) {
            HStack(spacing: 6) {
                PocketGlyph(icon: truncated ? "Search" : "ExpandMore", size: 16)
                Text(truncated ? "搜索不完整，继续搜索" : "显示更多").font(PFont.labelSmall)
            }.foregroundStyle(PColor.inkMuted)
                .frame(minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).disabled(loading)
            .padding(.horizontal, 22).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("home-content-continue")
    }
}
