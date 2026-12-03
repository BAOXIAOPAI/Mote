import Foundation
import SwiftData

extension Notification.Name {
    static let chatHistoryDidChange = Notification.Name("chatHistoryDidChange")
}

/// A locally stored chat transcript. Message payloads are encoded as JSON data
/// so the persisted schema remains compact and independent of SwiftData's
/// relationship graph machinery; they never include API credentials.
@Model
final class ChatConversation {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var favoritedAt: Date?
    var profileID: UUID?
    var modelName: String
    var messagesData: Data

    var messages: [ChatMessage] {
        get { (try? JSONDecoder().decode([ChatMessage].self, from: messagesData)) ?? [] }
        set { messagesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        favoritedAt: Date? = nil,
        profileID: UUID? = nil,
        modelName: String = "",
        messages: [ChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.favoritedAt = favoritedAt
        self.profileID = profileID
        self.modelName = modelName
        self.messagesData = (try? JSONEncoder().encode(messages)) ?? Data()
    }
}
