import Foundation
import ActivityKit

typealias Snapshot = [String:[String]]
let groupID = "group.ru.mesh.expressive.diary"
let snapshotKey = "diary.snapshot"

struct Bell {
    let title: String
    let room: String
    let start: Date
    let end: Date
    init?(_ raw: String) {
        let fields = raw.components(separatedBy: "|")
        guard fields.count == 5 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        guard let a = formatter.date(from: fields[0]+" "+fields[1]),
              let b = formatter.date(from: fields[0]+" "+fields[2]), a < b else { return nil }
        start = a; end = b; title = fields[3]; room = fields[4]
    }
}

extension Dictionary where Key == String, Value == [String] {
    func bells(at time: Date) -> [Bell] {
        (self["lessons"] ?? []).compactMap(Bell.init).filter { $0.end > time }.sorted { $0.start < $1.start }
    }
    func enabled(_ name: String) -> Bool { self["flags"]?.contains(name) == true }
}

@available(iOS 16.2, *)
struct LessonActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let room: String
        let from: Date
        let until: Date
        var next: String? = nil
        var isBreak: Bool = false
    }
}
