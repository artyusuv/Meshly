import SwiftUI
import Security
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
    private var didWarnWidgets = false
    private var didWarnLive = false
    private var lockEnabled: Bool { UserDefaults.standard.bool(forKey: "plus.lock") }

    func background() {
        saveLogin()
        if lockEnabled { locked = true }
    }

    private var loginQuery: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Meshly") + ".mos.session",
         kSecAttrAccount as String: "mos.ru"]
    }
    private let loginKeys = ["auth_token", "auth_cookies", "cookie_session_login", "mos_access_token",
        "mos_refresh_token", "mesh_refresh_token", "mos_id_session", "selected_region_id",
        "profile_id", "person_id", "student_id", "class_uid", "class_unit_id", "is_parent_account",
        "oauth_client_id", "oauth_client_secret", "oauth_client_device_type", "oauth_client_registered_at",
        "oauth_client_is_college", "plus.lock"]

    func forgetLogin() { SecItemDelete(loginQuery as CFDictionary) }

    private func saveLogin() {
        let d = UserDefaults.standard
        guard d.object(forKey: "plus.flag.RESTORE") == nil || d.bool(forKey: "plus.flag.RESTORE"),
              (d.object(forKey: "selected_region_id") == nil || d.integer(forKey: "selected_region_id") == 77),
              let token = d.string(forKey: "auth_token"), !token.isEmpty else { forgetLogin(); return }
        var values = [String:Any]()
        for key in loginKeys { values[key] = d.object(forKey: key) }
        guard let bytes = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0) else { return }
        var query = loginQuery
        query[kSecValueData as String] = bytes
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let result = SecItemAdd(query as CFDictionary, nil)
        if result == errSecDuplicateItem {
            SecItemUpdate(loginQuery as CFDictionary, [kSecValueData:bytes] as CFDictionary)
        }
    }

    func restoreLogin(completion: @escaping () -> Void) {
        let d = UserDefaults.standard
        guard d.object(forKey: "auth_token") == nil, d.object(forKey: "selected_region_id") == nil,
              d.object(forKey: "epgu_session_id") == nil, !d.bool(forKey: "meshly.restore.checked") else {
            completion(); return
        }
        var query = loginQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data,
              let values = (try? PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)) as? [String:Any],
              let token = values["auth_token"] as? String, !token.isEmpty else {
            completion(); return
        }
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Восстановить вход в дневник mos.ru") { allowed, _ in
            DispatchQueue.main.async {
                d.set(true, forKey: "meshly.restore.checked")
                if allowed {
                    for key in self.loginKeys { d.set(values[key], forKey: key) }
                } else { self.forgetLogin() }
                completion()
            }
        }
    }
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
            self.saveLogin()
            if value.enabled("SIRI") && !value.enabled("LOCK") {
                defaults.set(value.filter { ["lessons","tasks"].contains($0.key) }, forKey: snapshotKey)
            } else { defaults.removeObject(forKey: snapshotKey) }
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil,
               let group = UserDefaults(suiteName: groupID) {
                if value.enabled("WIDGETS") { group.set(value, forKey: snapshotKey) }
                else { group.removeObject(forKey: snapshotKey) }
                WidgetCenter.shared.reloadAllTimelines()
            } else if value.enabled("WIDGETS") && !old.enabled("WIDGETS") && !self.didWarnWidgets {
                self.didWarnWidgets = true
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
        let snapshot = data
        let prior = lastLive
        lastLive = Task { @MainActor in
            await prior?.value
            guard self.data == snapshot else { return }
            let now = Date()
            let all = Activity<LessonActivity>.activities
            let bells = snapshot.bells(at: now)
            guard snapshot.enabled("LIVE"), let bell = bells.first,
                  ActivityAuthorizationInfo().areActivitiesEnabled else {
                for item in all { await item.end(nil, dismissalPolicy: .immediate) }
                self.didWarnLive = false
                return
            }
            let calendar = Calendar.current
            let previous = (snapshot["lessons"] ?? []).compactMap(Bell.init)
                .filter { $0.end <= now && calendar.isDate($0.end, inSameDayAs: bell.start) }
                .max { $0.end < $1.end }
            let gap = bell.start > now && previous != nil
            let waiting = bell.start > now && !gap
            let following = bells.first { $0.start >= bell.end && calendar.isDate($0.start, inSameDayAs: bell.start) }
            let next = gap ? bell : following
            let hint = next.map { b -> String in
                let time = b.start.formatted(date: .omitted, time: .shortened)
                return [time, b.title, b.room].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let state = LessonActivity.ContentState(
                title: gap ? "Перемена" : bell.title,
                room: gap ? "До урока" : bell.room,
                from: gap ? (previous?.end ?? now) : bell.start,
                until: gap ? bell.start : bell.end, next: hint, isBreak: gap)
            let content = ActivityContent(state: state, staleDate: state.until)
            self.scheduleRefresh(at: waiting ? bell.start : state.until)
            var retained: Activity<LessonActivity>?
            for item in all {
                let old = item.content.state
                if retained == nil && calendar.isDate(old.from, inSameDayAs: state.from)
                    && (!waiting || old.from == state.from)
                    && (old.from <= now || old.from == state.from) {
                    retained = item
                } else {
                    await item.end(nil, dismissalPolicy: .immediate)
                }
            }
            guard self.data == snapshot else { return }
            if let current = retained {
                if current.content.state != state { await current.update(content) }
                return
            }
            do {
                if !waiting {
                    _ = try Activity.request(attributes: LessonActivity(), content: content, pushType: nil)
                } else if #available(iOS 26.0, *) {
                    let alert = AlertConfiguration(title: "Meshly", body: "Начинается учебный день", sound: .default)
                    _ = try Activity.request(attributes: LessonActivity(), content: content,
                        pushType: nil, style: .standard, alertConfiguration: alert, start: state.from)
                }
            } catch {
                if !self.didWarnLive {
                    self.didWarnLive = true
                    self.message = "Не удалось запустить карточку дня. Проверь разрешение Live Activities и подпись расширения."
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
