import SwiftUI
import WidgetKit
import ActivityKit

struct Entry: TimelineEntry {
    let date: Date
    let lines: [String]
}

struct Provider: TimelineProvider {
    let field: String
    func placeholder(in context: Context) -> Entry { Entry(date: Date(), lines: ["Meshly"]) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(entries().first ?? placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: entries(), policy: .after(Date().addingTimeInterval(3600))))
    }
    private func entries() -> [Entry] {
        let now = Date()
        guard let defaults = UserDefaults(suiteName: groupID),
              let data = defaults.dictionary(forKey: snapshotKey) as? Snapshot,
              data.enabled("WIDGETS") else {
            return [Entry(date: now, lines: ["Открой Meshly и проверь доступ к виджетам"])]
        }
        let times = [now] + (field == "lessons" ? data.bells(at: now).map(\.end) : [])
        return times.map { date in
            let lines = field == "lessons" ? data.bells(at: date).prefix(4).map {
                $0.start.formatted(date: .omitted, time: .shortened) + "  " + $0.title + "  " + $0.room
            } : data[field] ?? []
            return Entry(date: date, lines: lines.isEmpty ? ["Нет данных"] : lines)
        }
    }
}

@MainActor
private func diaryConfig(field: String, name: String) -> some WidgetConfiguration {
        StaticConfiguration(kind: "diary."+field, provider: Provider(field: field)) { entry in
            let body = VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.headline).foregroundStyle(.indigo)
                ForEach(entry.lines.indices, id: \.self) { i in
                    Text(entry.lines[i]).font(field == "balance" ? .title2.bold() : .caption)
                        .lineLimit(2).privacySensitive()
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if #available(iOS 17, *) { body.containerBackground(.fill.tertiary, for: .widget) }
            else { body.padding() }
        }.configurationDisplayName(name).description("Последние данные дневника")
            .supportedFamilies([.systemSmall, .systemMedium])
}

struct LessonsWidget: Widget { var body: some WidgetConfiguration { diaryConfig(field: "lessons", name: "Расписание") } }
struct TasksWidget: Widget { var body: some WidgetConfiguration { diaryConfig(field: "tasks", name: "Задания") } }
struct MarksWidget: Widget { var body: some WidgetConfiguration { diaryConfig(field: "marks", name: "Оценки") } }
struct BalanceWidget: Widget { var body: some WidgetConfiguration { diaryConfig(field: "balance", name: "Москвёнок") } }

struct BellActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LessonActivity.self) { c in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "book.closed.fill").font(.title3)
                        .foregroundStyle(.black).frame(width: 40, height: 40)
                        .background(Color(red: 0.81, green: 1, blue: 0.18), in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.isStale ? "Расписание" : c.state.title).font(.headline).lineLimit(2)
                        if c.isStale { Text("Открой Meshly для обновления").font(.caption) }
                        else {
                            Text(c.state.room).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Spacer(minLength: 0)
                    if !c.isStale {
                        Text(timerInterval: c.state.from...c.state.until, countsDown: true)
                            .font(.title2.bold()).monospacedDigit().frame(width: 90)
                            .foregroundStyle(Color(red: 0.81, green: 1, blue: 0.18))
                    }
                }
                if !c.isStale {
                    ProgressView(timerInterval: c.state.from...c.state.until, countsDown: false)
                        .labelsHidden().tint(Color(red: 0.81, green: 1, blue: 0.18))
                }
                if let next = c.state.next {
                    Text((c.isStale ? "По расписанию · " : "Далее · ") + next)
                        .lineLimit(1).font(.caption).foregroundStyle(.white.opacity(0.82))
                }
            }.foregroundStyle(.white).padding(16).activityBackgroundTint(Color(white: 0.075))
        } dynamicIsland: { c in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(c.isStale ? "Meshly" : c.state.room, systemImage: c.state.isBreak ? "cup.and.saucer.fill" : "book.closed.fill")
                        .foregroundStyle(Color(red: 0.81, green: 1, blue: 0.18)).font(.subheadline.bold()).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !c.isStale {
                        Text(timerInterval: c.state.from...c.state.until, countsDown: true)
                            .font(.headline).monospacedDigit().frame(width: 76)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(c.isStale ? "Открой Meshly для обновления" : c.state.title).font(.headline).lineLimit(1)
                        if !c.isStale {
                            ProgressView(timerInterval: c.state.from...c.state.until, countsDown: false)
                                .labelsHidden().tint(Color(red: 0.81, green: 1, blue: 0.18))
                        }
                        if let next = c.state.next { Text(next).lineLimit(1).font(.caption).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                if c.isStale || c.state.isBreak || c.state.room.isEmpty {
                    Image(systemName: c.state.isBreak ? "cup.and.saucer.fill" : "book.closed.fill").foregroundStyle(Color(red: 0.81, green: 1, blue: 0.18))
                } else {
                    Text(c.state.room.replacingOccurrences(of: "Каб. ", with: "")).font(.caption.bold()).lineLimit(1).foregroundStyle(Color(red: 0.81, green: 1, blue: 0.18))
                }
            } compactTrailing: {
                if !c.isStale { Text(timerInterval: c.state.from...c.state.until, countsDown: true).monospacedDigit().frame(width: 54) }
                else { Text("М") }
            } minimal: { Image(systemName: c.state.isBreak ? "cup.and.saucer.fill" : "book.closed.fill").foregroundStyle(Color(red: 0.81, green: 1, blue: 0.18)) }
        }
    }
}

@main
struct DiaryBundle: WidgetBundle {
    var body: some Widget {
        LessonsWidget()
        TasksWidget()
        MarksWidget()
        BalanceWidget()
        BellActivity()
    }
}
