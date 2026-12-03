import Foundation
import SwiftData

/// Uses the existing SwiftData container without changing the translation schema
/// or storing any provider credentials alongside transcripts.
@MainActor
final class ChatConversationStore {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    @discardableResult
    func save(
        id: UUID,
        messages: [ChatMessage],
        profileID: UUID?,
        modelName: String,
        now: Date = .now
    ) throws -> ChatConversation {
        let descriptor = FetchDescriptor<ChatConversation>(predicate: #Predicate { $0.id == id })
        let conversation: ChatConversation
        if let existing = try context.fetch(descriptor).first {
            conversation = existing
        } else {
            let question = messages.first { $0.role == "user" }?.content ?? ""
            conversation = ChatConversation(id: id, title: String(question.prefix(30)), createdAt: now, updatedAt: now)
            context.insert(conversation)
        }
        conversation.messages = messages
        conversation.profileID = profileID
        conversation.modelName = modelName
        conversation.updatedAt = now
        try context.save()
        NotificationCenter.default.post(name: .chatHistoryDidChange, object: id)
        return conversation
    }

    func conversations(matching query: String = "") throws -> [ChatConversation] {
        let records = try context.fetch(FetchDescriptor<ChatConversation>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))
        let favorites = records.filter { $0.favoritedAt != nil }
            .sorted { ($0.favoritedAt ?? .distantPast) < ($1.favoritedAt ?? .distantPast) }
        let ordered = favorites + records.filter { $0.favoritedAt == nil }
        guard !query.isEmpty else { return ordered }
        return ordered.filter { conversation in
            conversation.title.localizedCaseInsensitiveContains(query) ||
                conversation.modelName.localizedCaseInsensitiveContains(query) ||
                conversation.messages.contains { $0.content.localizedCaseInsensitiveContains(query) }
        }
    }

    func toggleFavorite(_ conversation: ChatConversation, now: Date = .now) throws {
        let previous = conversation.favoritedAt
        conversation.favoritedAt = previous == nil ? now : nil
        do {
            try context.save()
        } catch {
            conversation.favoritedAt = previous
            throw error
        }
    }

    @discardableResult
    func delete(_ identifiers: Set<UUID>) throws -> Set<UUID> {
        let records = try context.fetch(FetchDescriptor<ChatConversation>()).filter { identifiers.contains($0.id) }
        let deleted = Set(records.map(\.id))
        for record in records { context.delete(record) }
        try context.save()
        NotificationCenter.default.post(name: .chatHistoryDidChange, object: deleted)
        return deleted
    }

    @discardableResult
    func deleteUnfavorited() throws -> Set<UUID> {
        let records = try context.fetch(FetchDescriptor<ChatConversation>(predicate: #Predicate { $0.favoritedAt == nil }))
        return try delete(Set(records.map(\.id)))
    }
}
