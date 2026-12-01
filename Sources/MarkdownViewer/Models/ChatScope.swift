import Foundation

/// Which conversation the Discuss panel is showing. Document scopes keep the
/// legacy path key so existing drafts and conversations stay with their file;
/// work-unit scopes get their own conversation for the nested group.
enum ChatScope: Equatable {
    case document(path: String, name: String)
    case workUnit(id: UUID, name: String)

    /// Prefix distinguishing persisted work-unit conversations from document
    /// paths, which are their own conversation keys.
    static let workUnitKeyPrefix = "workunit:"

    /// The key used for conversations, drafts and in-flight streams.
    var id: String {
        switch self {
        case .document(let path, _): return path
        case .workUnit(let id, _): return Self.workUnitKeyPrefix + id.uuidString
        }
    }

    var displayName: String {
        switch self {
        case .document(_, let name): return name
        case .workUnit(_, let name): return name
        }
    }

    var isWorkUnit: Bool {
        if case .workUnit = self { return true }
        return false
    }
}

/// One document's text offered to the model as chat context.
struct ChatContextDocument: Equatable {
    let name: String
    let text: String
}

/// A browser tab offered to a group chat. The model receives its title and
/// current URL; `LLMClient` may fetch only URLs listed here.
struct ChatContextBrowserPage: Equatable {
    let id: UUID
    let title: String
    let url: String
}

/// The content a scope can draw on when composing the next request.
struct ChatContext: Equatable {
    var documents: [ChatContextDocument] = []
    /// Browser tabs nested in the same group, and the only URLs the chat's
    /// fetch tool may read. Never populated for a document chat.
    var browserPages: [ChatContextBrowserPage] = []
    /// The worktree whose files the assistant may read when the user asks
    /// about them by name. Nil for a top-level document chat.
    var worktreeRootPath: String?

    static func document(name: String, text: String?) -> Self {
        ChatContext(documents: text.map { [ChatContextDocument(name: name, text: $0)] } ?? [])
    }
}
