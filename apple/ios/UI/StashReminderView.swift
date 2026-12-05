import SwiftUI

enum StashReminderPresentation {
    static func choices(now: Date, calendar: Calendar = .current) -> [(String, Date)] {
        let today = calendar.startOfDay(for: now)
        func at(_ days: Int, _ hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: days, to: today)!)!
        }
        let hour = calendar.date(bySetting: .second, value: 0, of: now.addingTimeInterval(3600))!
        var result = [("1 小时后", hour)]
        if now < at(0, 20).addingTimeInterval(-1800) { result.append(("今晚 20:00", at(0, 20))) }
        result += [("明天 9:00", at(1, 9)), ("后天 9:00", at(2, 9))]
        let daysToMonday = (9 - calendar.component(.weekday, from: today)) % 7
        let monday = daysToMonday == 0 ? 7 : daysToMonday
        if monday > 2 { result.append(("下周一 9:00", at(monday, 9))) }
        return result
    }
    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case -1: return "昨天"
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        case 3...6: return "周" + ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
        default:
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return (parts.year == calendar.component(.year, from: now) ? "" : "\(parts.year!)年") + "\(parts.month!)月\(parts.day!)日"
        }
    }
    static func label(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        day(date, now: now, calendar: calendar) + " " + String(format: "%d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
}

/// StashRemindSheet uses day pills and two stepping columns, even on iOS.
struct StashReminderView: View {
    let subject: String
    let current: Date?
    let save: (Date?) -> Void
    @State private var now = Date()
    @State private var custom = false
    @State private var day = Date()
    @State private var hour = 9
    @State private var minute = 0
    private var motion = PocketMotionPolicy()
    private var calendar: Calendar { .current }
    private var selected: Date { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)! }
    init(subject: String, current: Date?, save: @escaping (Date?) -> Void) {
        self.subject = subject; self.current = current; self.save = save
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(StashReminderPresentation.choices(now: now), id: \.0) { label, date in
                    Button { save(date) } label: {
                        HStack(spacing: 12) {
                            PocketGlyph(icon: "NotificationsNone", size: 19)
                            Text(label).pocketText(PType.body).frame(maxWidth: .infinity, alignment: .leading)
                            if StashReminderPresentation.label(date, now: now) != label { Text(StashReminderPresentation.label(date, now: now)).pocketText(PType.caption).foregroundStyle(PColor.muted) }
                        }.padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
                    }.accessibilityIdentifier("stash-remind:" + label)
                }
                Button { withAnimation(motion.animation(PocketMotion.unfold)) { custom.toggle() } } label: {
                    HStack {
                        PRow(title: "选个时间", icon: "Tune", chevron: false)
                        PocketGlyph(icon: "ExpandMore", size: 16).rotationEffect(.degrees(custom ? 180 : 0)).foregroundStyle(PColor.muted).padding(.trailing, 12)
                    }
                }.accessibilityIdentifier("stash-remind-custom")
                if custom {
                    VStack(spacing: 6) {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(0..<14) { ahead in
                                    let date = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now))!
                                    Button { day = date } label: {
                                        Text(StashReminderPresentation.day(date, now: now)).pocketText(PType.labelSmall)
                                            .padding(.horizontal, 12).padding(.vertical, 6)
                                            .background(calendar.isDate(date, inSameDayAs: day) ? PColor.accentSoft : PColor.fill, in: Capsule())
                                            .foregroundStyle(calendar.isDate(date, inSameDayAs: day) ? PColor.onAccentSoft : PColor.ink).frame(minHeight: 48)
                                    }.accessibilityIdentifier("stash-remind-day:\(ahead)")
                                }
                            }
                        }.scrollIndicators(.hidden)
                        HStack(spacing: 6) {
                            stepper(value: $hour, count: 24, step: 1, label: "小时", tag: "stash-remind-hour")
                            Text(":").pocketText(PType.titleLarge).foregroundStyle(PColor.muted)
                            stepper(value: $minute, count: 60, step: 5, label: "分钟", tag: "stash-remind-minute")
                        }
                        Button { save(selected) } label: {
                            Text(selected > now ? "设为 " + StashReminderPresentation.label(selected, now: now) : "这个时间已经过了").frame(maxWidth: .infinity)
                        }.buttonStyle(PocketButtonStyle(primary: true)).disabled(selected <= now).accessibilityIdentifier("stash-remind-set")
                    }.padding(.top, 4).padding(.bottom, 8).transition(.opacity)
                }
                if current != nil {
                    Button(role: .destructive) { save(nil) } label: { PRow(title: "不用提醒了", icon: "Close", chevron: false) }.accessibilityIdentifier("stash-remind-clear")
                }
            }.padding(.horizontal, 14).padding(.bottom, 8).pocketSheetContent()
        }.pocketScreen().pocketNavigation(title: "提醒", subtitle: subject)
            .task {
                now = Date(); custom = current != nil
                day = max(calendar.startOfDay(for: now), calendar.startOfDay(for: current ?? calendar.date(byAdding: .day, value: 1, to: now)!))
                hour = current.map { calendar.component(.hour, from: $0) } ?? 9
                minute = (current.map { calendar.component(.minute, from: $0) } ?? 0) / 5 * 5
            }
    }
    private func stepper(value: Binding<Int>, count: Int, step: Int, label: String, tag: String) -> some View {
        VStack(spacing: 0) {
            PocketIconButton(icon: "ExpandLess", label: label + " 加") { value.wrappedValue = (value.wrappedValue + step) % count }.accessibilityIdentifier(tag + "-up")
            Text(String(format: "%02d", value.wrappedValue)).pocketText(PType.titleLarge).frame(width: 56).accessibilityIdentifier(tag)
            PocketIconButton(icon: "ExpandMore", label: label + " 减") { value.wrappedValue = (value.wrappedValue - step + count) % count }.accessibilityIdentifier(tag + "-down")
        }
    }
}
