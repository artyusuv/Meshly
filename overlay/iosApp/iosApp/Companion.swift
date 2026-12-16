import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents
import LocalAuthentication
import ComposeApp
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif

final class Companion: NSObject, ObservableObject, DiaryCompanion {
    static let shared = Companion()
    @Published var locked = UserDefaults.standard.bool(forKey: "plus.lock")
    @Published var message: String?
    private var data = Snapshot()
    private var unlocking = false
    private var lastLive: Task<Void, Never>?
    private var nextRefresh: Timer?
    private var lockEnabled: Bool { UserDefaults.standard.bool(forKey: "plus.lock") }

    func background() { if lockEnabled { locked = true } }
    func active() {
        if locked { unlock() }
        else { refresh() }
    }
    func unlock() {
        guard locked, !unlocking else { return }
        unlocking = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Открыть дневник") { ok, _ in
            DispatchQueue.main.async {
                self.unlocking = false
                if ok { self.locked = false; self.refresh() }
            }
        }
    }

    func update(payload: String) {
        guard let value = try? JSONDecoder().decode(Snapshot.self, from: Data(payload.utf8)) else { return }
        DispatchQueue.main.async {
            let old = self.data
            self.data = value
            let defaults = UserDefaults.standard
            defaults.set(value.enabled("LOCK"), forKey: "plus.lock")
            if value.enabled("SIRI") && !value.enabled("LOCK") {
                defaults.set(value.filter { ["lessons","tasks"].contains($0.key) }, forKey: snapshotKey)
            } else { defaults.removeObject(forKey: snapshotKey) }
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil,
               let group = UserDefaults(suiteName: groupID) {
                if value.enabled("WIDGETS") { group.set(value, forKey: snapshotKey) }
                else { group.removeObject(forKey: snapshotKey) }
                WidgetCenter.shared.reloadAllTimelines()
            } else if value.enabled("WIDGETS") && !old.enabled("WIDGETS") {
                self.message = "В подписи нет App Group для виджетов. Нужна общая группа приложения и расширения."
            }
            if !value.enabled("ALARM") { self.cancelWake() }
            self.refresh()
        }
    }

    func refresh() {
        guard !data.isEmpty, !locked, UIApplication.shared.applicationState == .active else { return }
        let icon = data.enabled("ICON") ? "Night" : nil
        let app = UIApplication.shared
        if app.supportsAlternateIcons && app.alternateIconName != icon {
            app.setAlternateIconName(icon) { error in
                if error != nil { DispatchQueue.main.async { self.message = "Не удалось изменить иконку" } }
            }
        }
        nextRefresh?.invalidate()
        guard #available(iOS 16.2, *) else { return }
        let now = Date()
        let live = data.enabled("LIVE"), island = data.enabled("ISLAND")
        let lessons = (live || island) ? data.bells(at: now) : []
        let prior = lastLive
        lastLive = Task { @MainActor in
            await prior?.value
            guard self.data.enabled("LIVE") == live, self.data.enabled("ISLAND") == island else { return }
            let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
            let states = lessons.map { b in
                LessonActivity.ContentState(title: b.title, room: b.room, from: b.start,
                    until: b.end, island: island, lockScreen: live)
            }
            var reserved = Set<Date>()
            for activity in Activity<LessonActivity>.activities {
                let state = activity.content.state
                if !enabled || !states.contains(state) || state.until <= Date() || !reserved.insert(state.from).inserted {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
            guard enabled, let first = states.first else { return }
            self.scheduleRefresh(at: first.from > now ? first.from : first.until)
            for state in states where state.until > Date() && reserved.insert(state.from).inserted {
                let content = ActivityContent(state: state, staleDate: state.until)
                do {
                    if state.from <= Date() {
                        _ = try Activity.request(attributes: LessonActivity(), content: content, pushType: nil)
                    } else if #available(iOS 26.0, *) {
                        let alert = AlertConfiguration(title: "Meshly", body: "Начинается урок", sound: .default)
                        _ = try Activity.request(attributes: LessonActivity(), content: content,
                            pushType: nil, style: .standard, alertConfiguration: alert, start: state.from)
                    }
                } catch {
                    self.message = "iOS не запустила часть карточек уроков. Проверь лимит Live Activities и разрешения."
                    break
                }
            }
        }
    }
    private func scheduleRefresh(at date: Date) {
        nextRefresh?.invalidate()
        nextRefresh = Timer.scheduledTimer(withTimeInterval: max(1, date.timeIntervalSinceNow + 0.3), repeats: false) { [weak self] _ in
            self?.refresh()
        }
    }

    private let wakeID = UUID(uuidString: "68B4EBA2-7CD0-41D6-A9E5-4A35AF78866F")!
    private func cancelWake() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [wakeID.uuidString])
        #if canImport(AlarmKit)
        if #available(iOS 26, *) { try? AlarmManager.shared.cancel(id: wakeID) }
        #endif
    }
    func scheduleWake(iso: String) {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let date = df.date(from: iso), date > Date() else { return }
        Task { @MainActor in
            do {
                #if canImport(AlarmKit)
                if #available(iOS 26, *) {
                    guard try await AlarmManager.shared.requestAuthorization() == .authorized else {
                        message = "Нет доступа к будильникам"; return
                    }
                    let stop = AlarmButton(text: "Выключить", textColor: .white, systemImageName: "stop.fill")
                    let alert = AlarmPresentation.Alert(title: "Пора в школу", stopButton: stop)
                    let attributes = AlarmAttributes<SchoolWake>(presentation: AlarmPresentation(alert: alert), metadata: SchoolWake(), tintColor: .indigo)
                    let config = AlarmManager.AlarmConfiguration<SchoolWake>.alarm(schedule: .fixed(date), attributes: attributes)
                    cancelWake()
                    _ = try await AlarmManager.shared.schedule(id: wakeID, configuration: config)
                    message = "Будильник на " + date.formatted()
                    return
                }
                #endif
                let center = UNUserNotificationCenter.current()
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    message = "Нет разрешения на уведомления"; return
                }
                let note = UNMutableNotificationContent()
                note.title = "Пора в школу"; note.sound = .default
                let parts = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute], from: date)
                try await center.add(UNNotificationRequest(identifier: wakeID.uuidString, content: note,
                    trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
                message = "До iOS 26 доступно только уведомление. Оно назначено на " + date.formatted()
            } catch { message = "Не удалось установить будильник" }
        }
    }
}

#if canImport(AlarmKit)
@available(iOS 26, *)
struct SchoolWake: AlarmMetadata {}
#endif

@available(iOS 16, *)
struct LessonIntent: AppIntent {
    static var title: LocalizedStringResource = "Какой урок?"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let data = UserDefaults.standard.dictionary(forKey: snapshotKey) as? Snapshot
        let lesson = data?.bells(at: Date()).first
        let answer = lesson.map { $0.title + " · " + $0.room + " · " + $0.start.formatted(date: .abbreviated, time: .shortened) }
            ?? "Открой дневник и включи Siri. При блокировке дневника ответы выключены."
        return .result(dialog: "\(answer)")
    }
}

@available(iOS 16, *)
struct TasksIntent: AppIntent {
    static var title: LocalizedStringResource = "Что задано?"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let tasks = (UserDefaults.standard.dictionary(forKey: snapshotKey) as? Snapshot)?["tasks"] ?? []
        let answer = tasks.isEmpty ? "Нет доступных заданий" : tasks.joined(separator: ". ")
        return .result(dialog: "\(answer)")
    }
}

@available(iOS 16, *)
struct SchoolShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LessonIntent(), phrases: ["Какой урок в \(.applicationName)"], shortTitle: "Урок", systemImageName: "clock")
        AppShortcut(intent: TasksIntent(), phrases: ["Что задано в \(.applicationName)"], shortTitle: "Задания", systemImageName: "book")
    }
}
