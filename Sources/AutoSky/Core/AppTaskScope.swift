import Foundation
import AppKit
import CoreServices

struct InstalledApp: Sendable {
    let url: URL
    let bundleID: String
    let displayName: String
    let names: [String]

    func matchesName(_ name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return names.contains { $0.lowercased() == key } || bundleID.lowercased() == key
    }
}

enum InstalledAppCatalog {
    static func load() -> [InstalledApp] {
        let fm = FileManager.default
        let roots = ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
                     "/System/Applications", "/System/Applications/Utilities"]
        var byID: [String: InstalledApp] = [:]
        for root in roots {
            let urls = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                    includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                      byID[id] == nil else { continue }
                let localized = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String
                let indexed = MDItemCreate(kCFAllocatorDefault, url.path as CFString).flatMap {
                    MDItemCopyAttribute($0, kMDItemDisplayName) as? String
                }
                let fileName = url.deletingPathExtension().lastPathComponent
                let aliases = [indexed, localized, fm.displayName(atPath: url.path),
                               bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                               bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, fileName]
                    .compactMap { $0 }
                    .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
                    .filter { !$0.isEmpty }
                let name = indexed ?? localized ?? fileName
                // The final component of common multiword app names is often
                // how the user refers to it (e.g. Google Chrome as Chrome).
                // Ambiguous aliases still require an unambiguous catalog match.
                let shortNames = aliases.compactMap { label -> String? in
                    let words = label.split(separator: " ")
                    guard words.count > 1, let last = words.last, last.count >= 4,
                          last.allSatisfy({ $0.isASCII && $0.isLetter }),
                          !["Browser", "Agent", "Player", "Studio", "Editor", "Viewer", "Office"].contains(String(last))
                    else { return nil }
                    return String(last)
                }
                byID[id] = InstalledApp(url: url, bundleID: id,
                                         displayName: name, names: Array(Set(aliases + shortNames)))
            }
        }
        return byID.values.sorted { $0.displayName < $1.displayName }
    }

    static func exact(_ query: String, in apps: [InstalledApp]) -> InstalledApp? {
        let candidates = apps.filter { $0.matchesName(query) }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// Retain the owner of an explicitly requested in-app feature. A feature such as
/// “日历” must not be resolved as an independent application in “京ME的日历”.
struct AppTaskScope: Sendable {
    let app: InstalledApp
    let feature: String
    var context: String {
        "已绑定用户指定应用：\(app.displayName)（\(app.bundleID)）。目标功能：\(feature)。在该应用内操作，不要打开功能同名的其他应用或网站。"
    }

    static func infer(_ goal: String, apps: [InstalledApp]) -> Self? {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only bind clear in-app tasks. Cross-application tasks retain the general planner.
        guard text.range(of: #"打开|进入|查看|访问|使用|启动|在|open|launch|in "#,
                         options: [.regularExpression, .caseInsensitive]) != nil,
              text.range(of: #"发到|发送到|发给|跨应用|复制到|粘贴到|转发到|切换到|分别打开|同步到|导入|导出"#,
                         options: .regularExpression) == nil else { return nil }

        var owners: [(InstalledApp, Range<String.Index>)] = []
        var named: [InstalledApp] = []
        for app in apps {
            var isNamed = false
            for name in app.names.sorted(by: { $0.count > $1.count }) where name.count >= 2 {
                let token = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z0-9])"
                guard let range = text.range(of: token, options: [.regularExpression, .caseInsensitive]) else { continue }
                let prefix = String(text[..<range.lowerBound])
                if prefix.range(of: #"(?:不要|别|禁止|不用|不是)\s*(?:打开|启动|进入|使用)?\s*$"#,
                                options: .regularExpression) != nil { continue }
                isNamed = true
                let tail = text[range.upperBound...]
                if let marker = tail.range(of: #"^\s*(?:(?:浏览器|应用|客户端|软件|窗口|网页)\s*)?(里面的|里的|中的|内的|的|里面|里|内|中|'s)\s*"#,
                                          options: [.regularExpression, .caseInsensitive]) {
                    owners.append((app, range.lowerBound..<marker.upperBound))
                } else if prefix.range(of: #"^(请|帮我|请帮我|现在|给我|麻烦你)*\s*(打开|启动|进入|查看|访问|在|open|launch)\s*(当前|已打开的)?\s*$"#,
                                       options: [.regularExpression, .caseInsensitive]) != nil,
                          !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          tail.range(of: #"^\s*(和|与|以及|或|、|，|,|and\b)"#,
                                     options: [.regularExpression, .caseInsensitive]) == nil {
                    owners.append((app, range))
                }
            }
            if isNamed { named.append(app) }
        }

        let ownerIDs = Set(owners.map { $0.0.bundleID })
        if ownerIDs.count == 1, let owner = owners.max(by: { $0.1.upperBound < $1.1.upperBound }) {
            let feature = String(text[owner.1.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !feature.isEmpty { return Self(app: owner.0, feature: feature) }
        }
        // Direct app launch: exact application name at the end of the request.
        if named.count == 1, let app = named.first {
            let stripped = text.replacingOccurrences(of: #"^(请|帮我|请帮我|现在|给我|麻烦你)*\s*(打开|启动|进入|open|launch)\s*"#,
                                                     with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if app.matchesName(stripped) { return Self(app: app, feature: "打开应用") }
        }
        return nil
    }

    /// Standalone commands with an explicit application owner supersede an
    /// earlier waiting/paused task rather than becoming a mixed instruction.
    static func beginsNewTask(_ text: String, apps: [InstalledApp]) -> Bool {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(of: #"^(继续|接着|然后|再|补充|改成|改为|是|确认)"#, options: .regularExpression) == nil,
              s.range(of: #"^(请|帮我|请帮我|现在|给我|麻烦你)*\s*(打开|启动|进入|查看|访问|在|使用|open|launch|show)"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
        else { return false }
        return infer(s, apps: apps) != nil
    }
}
