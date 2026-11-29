import AppKit

enum ChatGPTDot {
    static let displayName = "Squire"
    static let bundleID = "com.openai.codex"
    static let homeURL = URL(string: "codex://dots")!
    static let preferenceKey = "squireDotURL"

    @MainActor static var applicationURL: URL? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).compactMap(\.bundleURL)
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        return (running + [URL(fileURLWithPath: "/Applications/ChatGPT.app")] + [registered].compactMap { $0 })
            .first { url in
                guard let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID else { return false }
                return bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "ChatGPT" ||
                       bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "ChatGPT"
            }
    }

    /// ChatGPT handles an HTTPS Dot conversation link separately from its codex://dots home link.
    static func conversationURL(from text: String) -> URL? {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: link), parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == "chatgpt.com",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        let items = parts.queryItems ?? []
        let ids = items.filter { $0.name == "id" }
        let messages = items.filter { $0.name == "message_id" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_~-")
        guard messages.count <= 1, ids.count + messages.count == items.count else { return nil }
        if let message = messages.first, message.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            return nil
        }
        let id: String
        if parts.path == "/dots" {
            guard ids.count == 1, let value = ids[0].value else { return nil }
            id = value
        } else {
            // The browser shows /dots/<id>, while the desktop link handler expects ?id=<id>.
            guard ids.isEmpty, parts.path.hasPrefix("/dots/") else { return nil }
            let pathID = parts.path.dropFirst("/dots/".count)
            id = String(pathID.last == "/" ? pathID.dropLast() : pathID)
            guard !["home", "start", "new", "import", "thread", "approve", "claim-email"].contains(id.lowercased()) else { return nil }
        }
        guard !id.isEmpty, id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        var desktop = URLComponents()
        desktop.scheme = "https"
        desktop.host = "chatgpt.com"
        desktop.path = "/dots"
        desktop.queryItems = [URLQueryItem(name: "id", value: id)] + messages
        return desktop.url
    }

    enum OpenError: LocalizedError {
        case missingApp, invalidLink
        var errorDescription: String? {
            switch self {
            case .missingApp: return "ChatGPT is not installed."
            case .invalidLink: return "Use a ChatGPT Dot conversation link."
            }
        }
    }

    @MainActor static func openSaved() async throws {
        try await open(link: UserDefaults.standard.string(forKey: preferenceKey))
    }

    @MainActor static func open(link: String? = nil) async throws {
        guard let app = applicationURL else { throw OpenError.missingApp }
        let url: URL
        if let link, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let conversation = conversationURL(from: link) else { throw OpenError.invalidLink }
            url = conversation
        } else {
            url = homeURL
        }
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
    }
}
