import Foundation
import SwiftData

/// Uses the existing SwiftData container without changing the translation schema
/// or storing any provider credentials alongside transcripts.
@MainActor
final class ChatConversationStore {
    private let context: ModelContext
    private let attachmentProcessor: ChatAttachmentProcessor?

    init(context: ModelContext, attachmentProcessor: ChatAttachmentProcessor? = nil) {
        self.context = context
        self.attachmentProcessor = attachmentProcessor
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
            let firstUser = messages.first { $0.role == "user" }
            let question = firstUser?.content ?? ""
            let title = question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? firstUser?.attachments.first?.fileName ?? "" : question
            conversation = ChatConversation(id: id, title: String(title.prefix(30)), createdAt: now, updatedAt: now)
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
        guard !records.isEmpty else { return deleted }
        let processor = try attachmentProcessor ?? ChatAttachmentProcessor()
        // 所有目录清理成功后才删记录。文件系统失败时仍保留全部记录，可安全、幂等地重试。
        // 只按本次记录的 UUID 删除，绝不信任消息里可能损坏的 URL 或 conversationID。
        for record in records { try processor.removeConversationAttachments(conversationID: record.id) }
        for record in records { context.delete(record) }
        do {
            try context.save()
        } catch {
            // 不 rollback 整个 context，避免撤销无关翻译或收藏的未保存变更。
            for record in records { context.insert(record) }
            throw error
        }
        NotificationCenter.default.post(name: .chatHistoryDidChange, object: deleted)
        return deleted
    }

    @discardableResult
    func deleteUnfavorited() throws -> Set<UUID> {
        let records = try context.fetch(FetchDescriptor<ChatConversation>(predicate: #Predicate { $0.favoritedAt == nil }))
        return try delete(Set(records.map(\.id)))
    }
}
