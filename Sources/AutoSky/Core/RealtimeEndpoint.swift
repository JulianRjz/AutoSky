import Foundation

enum RealtimeEndpoint {
    static func url(base: String, model: String) -> URL? {
        let raw = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw), parts.host?.isEmpty == false else { return nil }
        switch parts.scheme?.lowercased() {
        case "http", "ws": parts.scheme = "ws"
        case "https", "wss": parts.scheme = "wss"
        default: return nil
        }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        let path = parts.path.lowercased()
        if !path.contains("realtime") && !path.contains("speech") {
            parts.percentEncodedPath += "/realtime"
        }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !(parts.queryItems ?? []).contains(where: { $0.name == "model" }) {
            var query = URLComponents()
            query.queryItems = [URLQueryItem(name: "model", value: name)]
            let existing = parts.percentEncodedQuery ?? ""
            parts.percentEncodedQuery = (existing.isEmpty ? "" : existing + "&") + (query.percentEncodedQuery ?? "")
        }
        return parts.url
    }
}
