import AppKit
import Foundation
import SwiftData
import Testing
@testable import LightAIBar

@Suite(.serialized)
@MainActor
struct ChatConversationTests {
    @Test func upsertsACompleteTranscriptAndPreservesTitleFavoriteAndCreationDate() throws {
        let container = try memoryContainer()
        let store = ChatConversationStore(context: container.mainContext)
        let id = UUID()
        let firstDate = Date(timeIntervalSince1970: 1_000)
        let firstQuestion = String(repeating: "你好👨‍👩‍👧‍👦", count: 25)
        let original: [ChatMessage] = [.init(role: "user", content: firstQuestion), .init(role: "assistant", content: "first")]
        let firstProfile = UUID()
        let record = try store.save(id: id, messages: original, profileID: firstProfile, modelName: "first-model", now: firstDate)
        try store.toggleFavorite(record, now: firstDate)
        record.title = "自定义标题"
        var all = original
        for index in 0..<10 {
            all += [.init(role: "user", content: "question \(index)" + String(repeating: "问", count: 4_100)),
                    .init(role: "assistant", content: "answer \(index)")]
        }
        let secondProfile = UUID()
        let later = firstDate.addingTimeInterval(60)
        let updated = try store.save(id: id, messages: all, profileID: secondProfile, modelName: "second-model", now: later)
        #expect(updated.id == record.id)
        #expect(updated.messages == all)
        #expect(updated.createdAt == firstDate)
        #expect(updated.updatedAt == later)
        #expect(updated.favoritedAt == firstDate)
        #expect(updated.title == "自定义标题")
        #expect(updated.profileID == secondProfile)
        #expect(updated.modelName == "second-model")
        #expect(try store.conversations().count == 1)
    }

    @Test func diskStoreSurvivesReopeningAndRestoresEveryMessage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightAIBar-chat-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.store")
        let id = UUID()
        let profileID = UUID()
        let question = String(repeating: "持久化🙂", count: 2_000)
        let messages: [ChatMessage] = [.init(role: "user", content: question), .init(role: "assistant", content: "完整回答\n下一行")]
        try seedDiskStore(url: url, id: id, profileID: profileID, messages: messages)
        let reopened = try diskContainer(url)
        let store = ChatConversationStore(context: reopened.mainContext)
        let record = try #require(try store.conversations().first)
        #expect(record.id == id)
        #expect(record.profileID == profileID)
        #expect(record.title == String(question.prefix(30)))
        #expect(record.messages == messages)
        #expect(record.favoritedAt != nil)
        let session = ChatSession(messages: record.messages)
        #expect(session.messages == messages)
    }

    @Test func addingChatSchemaKeepsExistingTranslationHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightAIBar-migration-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.store")
        try seedTranslationOnlyStore(url)
        let expanded = try diskContainer(url)
        let translations = try expanded.mainContext.fetch(FetchDescriptor<TranslationRecord>())
        #expect(translations.count == 1)
        #expect(translations.first?.sourceText == "existing translation")
        #expect(translations.first?.targetText == "已有翻译")
        #expect(translations.first?.favoritedAt == Date(timeIntervalSince1970: 123))
        let store = ChatConversationStore(context: expanded.mainContext)
        try store.save(id: UUID(), messages: [.init(role: "user", content: "new chat")], profileID: nil, modelName: "model")
        #expect(try expanded.mainContext.fetchCount(FetchDescriptor<TranslationRecord>()) == 1)
        #expect(try store.conversations().count == 1)
    }

    @Test func searchFavoritesAndDeletionAreSeparateFromTranslations() throws {
        let container = try memoryContainer()
        let context = container.mainContext
        context.insert(TranslationRecord(sourceText: "do not delete", targetText: "翻译记录", sourceLanguage: .english,
                                         targetLanguage: .simplifiedChinese, engineType: .apple))
        let store = ChatConversationStore(context: context)
        let old = try store.save(id: UUID(), messages: [.init(role: "user", content: "Old Title")], profileID: nil,
                                 modelName: "model-a", now: Date(timeIntervalSince1970: 1))
        let recent = try store.save(id: UUID(), messages: [.init(role: "user", content: "Recent Title"),
                                                         .init(role: "assistant", content: "ANSWER match 中文")], profileID: nil,
                                    modelName: "model-b", now: Date(timeIntervalSince1970: 3))
        let middle = try store.save(id: UUID(), messages: [.init(role: "user", content: "Middle Title")], profileID: nil,
                                    modelName: "model-c", now: Date(timeIntervalSince1970: 2))
        #expect(try store.conversations().map(\.id) == [recent.id, middle.id, old.id])
        try store.toggleFavorite(old, now: Date(timeIntervalSince1970: 11))
        try store.toggleFavorite(middle, now: Date(timeIntervalSince1970: 12))
        #expect(try store.conversations().map(\.id) == [old.id, middle.id, recent.id])
        #expect(try store.conversations(matching: "old title").map(\.id) == [old.id])
        #expect(try store.conversations(matching: "answer MATCH").map(\.id) == [recent.id])
        #expect(try store.conversations(matching: "中文").map(\.id) == [recent.id])
        #expect(try store.conversations(matching: "MODEL-C").map(\.id) == [middle.id])
        #expect(try store.conversations(matching: "absent").isEmpty)
        let recentID = recent.id
        #expect(try store.deleteUnfavorited() == [recentID])
        #expect(try store.conversations().count == 2)
        let oldID = old.id
        #expect(try store.delete([oldID]) == [oldID])
        #expect(try store.conversations().map(\.id) == [middle.id])
        try store.toggleFavorite(middle)
        let middleID = middle.id
        #expect(try store.deleteUnfavorited() == [middleID])
        #expect(try store.conversations().isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<TranslationRecord>()) == 1)
    }

    @Test func chatControlsSaveImmediatelySwitchProfilesAndRestoreWithoutLosingContext() async throws {
        _ = NSApplication.shared
        let previousEnvironment = SharedEnvironment.shared
        let container = try memoryContainer()
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(),
                                                     appSettings: AppSettings(), modelContainer: container)
        defer { SharedEnvironment.shared = previousEnvironment }
        let domain = "ChatConversationUITests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AISettings(defaults: defaults, keychain: ChatTestCredentials())
        let firstID = settings.activeProfileID
        try settings.save(configuration: AIConfiguration(baseURL: "http://localhost:1234/v1", model: "first-model", apiKey: "", authentication: .none), apiKeyUpdate: nil)
        let secondID = settings.addProfile(name: "Second")
        try settings.save(configuration: AIConfiguration(baseURL: "http://localhost:11434/v1", model: "second-model", apiKey: "", authentication: .none), apiKeyUpdate: nil)
        settings.activateProfile(firstID)

        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { messages, config in
            if messages.count == 1 { return events }
            #expect(config.profileID == secondID)
            #expect(config.model == "second-model")
            #expect(messages.first?.content == "first question")
            return AsyncThrowingStream { stream in
                stream.yield(.delta("second answer"))
                stream.yield(.finished(reason: "stop"))
                stream.finish()
            }
        }
        let chat = AIChatViewController(session: session, settings: settings)
        let views = descendants(chat.view)
        let popup = try #require(views.compactMap { $0 as? NSPopUpButton }.first)
        #expect(popup.numberOfItems == 4) // two profiles, separator, management entry
        #expect(popup.itemTitles.last == String(localized: "Manage API settings…"))
        #expect(popup.itemTitles.contains { $0.contains("first-model") })
        session.draft = "first question"
        session.send(configuration: try settings.configuration())
        // Switching while an answer is streaming must not cancel it or relabel
        // that completed turn as having used the newly selected model.
        popup.selectItem(at: 1)
        _ = popup.sendAction(popup.action, to: popup.target)
        #expect(settings.activeProfileID == secondID)
        #expect(session.isSending)
        continuation.yield(.delta("first answer"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await waitFor { !session.isSending }
        let store = ChatConversationStore(context: container.mainContext)
        let firstRecord = try #require(try store.conversations().first)
        #expect(firstRecord.modelName == "first-model")
        #expect(firstRecord.profileID == firstID)
        #expect(firstRecord.messages.count == 2)
        let id = firstRecord.id
        // The New Chat action is synchronous; no render tick is needed to save.
        let newChat = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "New Chat") })
        newChat.performClick(nil)
        #expect(session.messages.isEmpty)
        #expect(try store.conversations().count == 1)
        chat.restoreConversation(firstRecord)
        #expect(settings.activeProfileID == firstID)
        #expect(session.messages.count == 2)
        popup.selectItem(at: 1)
        _ = popup.sendAction(popup.action, to: popup.target)
        session.draft = "follow-up"
        session.send(configuration: try settings.configuration())
        try await waitFor { !session.isSending }
        let updated = try #require(try store.conversations().first)
        #expect(updated.id == id)
        #expect(updated.messages.count == 4)
        #expect(updated.modelName == "second-model")
        #expect(try store.conversations().count == 1)
        let deleted = try store.delete([id])
        chat.forgetConversations(deleted)
        #expect(session.messages.isEmpty)
        #expect(try store.conversations().isEmpty)

        // 错误全文仍可选中复制和悬停查看，但不应把紧凑面板撑得过高。
        let longError = String(repeating: "context window exceeded; reduce the prompt. ", count: 1_000)
        session.error = longError
        try await waitFor { views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == longError } }
        let errorLabel = try #require(views.compactMap { $0 as? NSTextField }.first { $0.stringValue == longError })
        #expect(errorLabel.maximumNumberOfLines == 3)
        #expect(errorLabel.isSelectable)
        #expect(errorLabel.toolTip == longError)
        chat.view.widthAnchor.constraint(equalToConstant: 340).isActive = true
        #expect(chat.view.fittingSize.height < 600)
    }

    @Test func historyDefaultsToChatAndCanSwitchToTheExistingTranslationList() throws {
        _ = NSApplication.shared
        let previousEnvironment = SharedEnvironment.shared
        let container = try memoryContainer()
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(),
                                                     appSettings: AppSettings(), modelContainer: container)
        defer { SharedEnvironment.shared = previousEnvironment }
        let context = container.mainContext
        context.insert(TranslationRecord(sourceText: "translation", targetText: "翻译", sourceLanguage: .english,
                                         targetLanguage: .simplifiedChinese, engineType: .apple))
        let store = ChatConversationStore(context: context)
        for index in 0..<2 {
            try store.save(id: UUID(), messages: [.init(role: "user", content: "conversation \(index)")], profileID: nil, modelName: "model")
        }
        let history = HistoryViewController()
        let views = descendants(history.view)
        let table = try #require(views.compactMap { $0 as? NSTableView }.first)
        #expect(table.numberOfRows == 2)
        let picker = try #require(views.compactMap { $0 as? ModernSegmentedControl }.first)
        picker.selectedSegment = 1
        picker.onSelectionChange?(1)
        #expect(table.numberOfRows == 1)
        picker.selectedSegment = 0
        picker.onSelectionChange?(0)
        #expect(table.numberOfRows == 2)
    }

    @Test func deletingAnActiveConversationStopsItsPendingReplyWithoutResurrectingHistory() async throws {
        _ = NSApplication.shared
        let previousEnvironment = SharedEnvironment.shared
        let container = try memoryContainer()
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(),
                                                     appSettings: AppSettings(), modelContainer: container)
        defer { SharedEnvironment.shared = previousEnvironment }
        let domain = "ChatConversationDeleteTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AISettings(defaults: defaults, keychain: ChatTestCredentials())
        try settings.save(configuration: AIConfiguration(baseURL: "http://localhost:1234/v1", model: "model", apiKey: "", authentication: .none), apiKeyUpdate: nil)
        let store = ChatConversationStore(context: container.mainContext)
        let record = try store.save(id: UUID(), messages: [.init(role: "user", content: "saved question"),
                                                          .init(role: "assistant", content: "saved answer")],
                                    profileID: settings.activeProfileID, modelName: "model")
        let id = record.id
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { _, _ in events }
        let chat = AIChatViewController(session: session, settings: settings)
        chat.restoreConversation(record)
        session.draft = "pending follow-up"
        session.send(configuration: try settings.configuration())
        await Task.yield()
        #expect(session.isSending)
        let deleted = try store.delete([id])
        chat.forgetConversations(deleted)
        continuation.yield(.delta("late answer"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await Task.sleep(for: .milliseconds(20))
        #expect(!session.isSending)
        #expect(session.messages.isEmpty)
        #expect(try store.conversations().isEmpty)
    }

    @Test func restoringAnotherConversationCancelsTheOldReplyAndHandlesAMissingProfile() async throws {
        _ = NSApplication.shared
        let previousEnvironment = SharedEnvironment.shared
        let container = try memoryContainer()
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(),
                                                     appSettings: AppSettings(), modelContainer: container)
        defer { SharedEnvironment.shared = previousEnvironment }
        let domain = "ChatConversationRestoreTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AISettings(defaults: defaults, keychain: ChatTestCredentials())
        try settings.save(configuration: AIConfiguration(baseURL: "http://localhost:1234/v1", model: "model", apiKey: "", authentication: .none), apiKeyUpdate: nil)
        let profileID = settings.activeProfileID
        let store = ChatConversationStore(context: container.mainContext)
        let firstMessages: [ChatMessage] = [.init(role: "user", content: "first"), .init(role: "assistant", content: "first answer")]
        let secondMessages: [ChatMessage] = [.init(role: "user", content: "second"), .init(role: "assistant", content: "second answer")]
        let first = try store.save(id: UUID(), messages: firstMessages, profileID: profileID, modelName: "model")
        let second = try store.save(id: UUID(), messages: secondMessages, profileID: UUID(), modelName: "removed-model")
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { messages, configuration in
            if messages.last?.content == "pending" { return events }
            #expect(configuration.profileID == profileID)
            #expect(Array(messages.prefix(2)) == secondMessages)
            return AsyncThrowingStream { stream in
                stream.yield(.delta("continued second answer"))
                stream.yield(.finished(reason: "stop"))
                stream.finish()
            }
        }
        let chat = AIChatViewController(session: session, settings: settings)
        chat.restoreConversation(first)
        session.draft = "pending"
        session.send(configuration: try settings.configuration())
        await Task.yield()
        chat.restoreConversation(second)
        continuation.yield(.delta("late first answer"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await Task.sleep(for: .milliseconds(20))
        #expect(settings.activeProfileID == profileID)
        #expect(session.messages == secondMessages)
        #expect(first.messages == firstMessages)
        #expect(second.messages == secondMessages)
        session.draft = "continue second"
        session.send(configuration: try settings.configuration())
        try await waitFor { !session.isSending }
        #expect(first.messages == firstMessages)
        #expect(second.messages.count == 4)
        #expect(second.messages.last?.content == "continued second answer")
        #expect(second.profileID == profileID)
        #expect(try store.conversations().count == 2)
    }

    @Test func historyFavoriteAndClearControlsRespectFavoritesAndKeepBothKindsSeparate() throws {
        _ = NSApplication.shared
        let previousEnvironment = SharedEnvironment.shared
        let container = try memoryContainer()
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(),
                                                     appSettings: AppSettings(), modelContainer: container)
        defer { SharedEnvironment.shared = previousEnvironment }
        let context = container.mainContext
        let translation = TranslationRecord(sourceText: "delete translation", targetText: "删除翻译", sourceLanguage: .english,
                                            targetLanguage: .simplifiedChinese, engineType: .apple)
        let favoriteTranslation = TranslationRecord(sourceText: "keep translation", targetText: "保留翻译", sourceLanguage: .english,
                                                    targetLanguage: .simplifiedChinese, engineType: .apple)
        favoriteTranslation.favoritedAt = .now
        context.insert(translation)
        context.insert(favoriteTranslation)
        let store = ChatConversationStore(context: context)
        let favoriteChat = try store.save(id: UUID(), messages: [.init(role: "user", content: "keep chat")], profileID: nil, modelName: "model")
        try store.toggleFavorite(favoriteChat)
        let otherChat = try store.save(id: UUID(), messages: [.init(role: "user", content: "delete chat")], profileID: nil, modelName: "model")
        let otherID = otherChat.id
        let history = HistoryViewController()
        var deletedIDs = Set<UUID>()
        history.onDeleteConversations = { deletedIDs.formUnion($0) }
        let views = descendants(history.view)
        let table = try #require(views.compactMap { $0 as? NSTableView }.first)
        let picker = try #require(views.compactMap { $0 as? ModernSegmentedControl }.first)
        let clear = try #require(views.compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Clear All") })
        #expect(table.numberOfRows == 2)
        #expect(!clear.isHidden)
        let cell = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let favorite = try #require(descendants(cell).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Favorite") })
        favorite.performClick(nil)
        #expect(otherChat.favoritedAt != nil)
        #expect(clear.isHidden)
        favorite.performClick(nil)
        #expect(otherChat.favoritedAt == nil)
        #expect(!clear.isHidden)
        clear.performClick(nil)
        #expect(deletedIDs == [otherID])
        #expect(table.numberOfRows == 1)
        #expect(clear.isHidden)
        #expect(try store.conversations().map(\.id) == [favoriteChat.id])
        #expect(try context.fetchCount(FetchDescriptor<TranslationRecord>()) == 2)
        picker.selectedSegment = 1
        picker.onSelectionChange?(1)
        #expect(table.numberOfRows == 2)
        clear.performClick(nil)
        #expect(table.numberOfRows == 1)
        #expect(clear.isHidden)
        #expect(try context.fetch(FetchDescriptor<TranslationRecord>()).map(\.id) == [favoriteTranslation.id])
        #expect(try store.conversations().map(\.id) == [favoriteChat.id])
    }

    private func memoryContainer() throws -> ModelContainer {
        try ModelContainer(for: TranslationRecord.self, ChatConversation.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func diskContainer(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: TranslationRecord.self, ChatConversation.self, configurations: ModelConfiguration(url: url))
    }

    private func seedDiskStore(url: URL, id: UUID, profileID: UUID, messages: [ChatMessage]) throws {
        let container = try diskContainer(url)
        let store = ChatConversationStore(context: container.mainContext)
        let record = try store.save(id: id, messages: messages, profileID: profileID, modelName: "disk-model")
        try store.toggleFavorite(record)
    }

    private func seedTranslationOnlyStore(_ url: URL) throws {
        let container = try ModelContainer(for: TranslationRecord.self, configurations: ModelConfiguration(url: url))
        let record = TranslationRecord(sourceText: "existing translation", targetText: "已有翻译", sourceLanguage: .english,
                                       targetLanguage: .simplifiedChinese, engineType: .apple)
        record.favoritedAt = Date(timeIntervalSince1970: 123)
        container.mainContext.insert(record)
        try container.mainContext.save()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        let children = (view as? NSStackView)?.views ?? view.subviews
        return [view] + children.flatMap { descendants($0) }
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Chat did not finish in time")
    }
}

@MainActor
private final class ChatTestCredentials: AICredentialStore {
    func readAPIKey(account: String) -> String? { nil }
    func storeAPIKey(_ value: String, account: String) {}
    func deleteAPIKey(account: String) {}
}
