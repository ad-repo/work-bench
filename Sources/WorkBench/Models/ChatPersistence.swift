import Foundation

/// The on-disk form of the conversations that must survive a relaunch. Keys
/// are document paths or `workunit:` conversation ids, matching `ChatScope`.
struct SavedChats: Codable {
    var conversations: [String: SavedChatConversation] = [:]
}

/// A stored conversation. Streaming and error state are deliberately
/// transient, so only completed messages are written.
struct SavedChatConversation: Codable {
    var messages: [SavedChatMessage] = []
}

/// One stored chat message, preserving its identity, author, text, time and
/// producing model so restored transcripts look the same as before relaunch.
struct SavedChatMessage: Codable {
    let id: UUID
    let role: String
    let text: String
    let createdAt: Date
    let model: String?
}
