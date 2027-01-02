import Foundation

public struct DGLocalVerificationDetails: Equatable {
    public let iconFileId: Int64
    public let botId: Int64
    public let description: String

    public init(iconFileId: Int64, botId: Int64, description: String) {
        self.iconFileId = iconFileId
        self.botId = botId
        self.description = description
    }
}

public enum DGLocalVerification: String, CaseIterable {
    case none, major, hold, crow

    public var title: String {
        switch self {
        case .none: return "Выкл"
        case .major: return "Major"
        case .hold: return "Hold"
        case .crow: return "Developer"
        }
    }

    public var details: DGLocalVerificationDetails? {
        switch self {
        case .none: return nil
        case .major:
            return DGLocalVerificationDetails(iconFileId: 5909078961467431777, botId: 7487372978, description: "This user was verified by the organization \"Major\".")
        case .hold:
            return DGLocalVerificationDetails(iconFileId: 5913729775393840687, botId: 8365813836, description: "This user was verified by the organization \"Hold\".")
        case .crow:
            return DGLocalVerificationDetails(iconFileId: 5800995289124838177, botId: 8217627596, description: "This account is verified as official by the representatives of Telegram.")
        }
    }
}

/// Local-only decorations for the selected account; they never modify Telegram peer flags.
public enum DGVisualLabel: String, CaseIterable {
    case none, scam, fake, support, bot

    public var title: String {
        switch self {
        case .none: return "Без метки"
        case .scam: return "SCAM"
        case .fake: return "FAKE"
        case .support: return "SUPPORT"
        case .bot: return "BOT"
        }
    }

    public var badgeText: String {
        switch self {
        case .scam: return "SCAM"
        case .fake: return "FAKE"
        case .support: return "SUPPORT"
        case .bot: return "BOT"
        default: return ""
        }
    }
}

public struct DGVisualUsername: Codable, Equatable {
    public var name: String
    public var isActive: Bool
    public var addedAt: Int32
    public var tonPrice: Int64

    public init(name: String, isActive: Bool, addedAt: Int32 = Int32(Date().timeIntervalSince1970), tonPrice: Int64 = Int64.random(in: 9 ... 90)) {
        self.name = name
        self.isActive = isActive
        self.addedAt = addedAt
        self.tonPrice = tonPrice
    }

    private enum CodingKeys: String, CodingKey { case name, isActive, addedAt, tonPrice }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.isActive = try container.decode(Bool.self, forKey: .isActive)
        self.addedAt = try container.decodeIfPresent(Int32.self, forKey: .addedAt) ?? Int32(Date().timeIntervalSince1970)
        self.tonPrice = try container.decodeIfPresent(Int64.self, forKey: .tonPrice) ?? 9
    }
}

/// One snapshot shared by the real tab bar and its settings preview.
public struct DGTabBarLayout: Equatable {
    public let profile: Bool
    public let contacts: Bool
    public let calls: Bool
    public let news: Bool
    public let wide: Bool

    public init(profile: Bool, contacts: Bool, calls: Bool, wide: Bool, news: Bool = false) {
        self.profile = profile
        self.contacts = contacts
        self.calls = calls
        self.news = news
        self.wide = wide
    }
}

public final class DGSimpleSettings {
    public static let shared = DGSimpleSettings()
    public static let didChangeNotification = Notification.Name("donutgram.settings.didChange")
    public static let requestOfflineNotification = Notification.Name("donutgram.ghost.requestOffline")
    /// `requestOfflineNotification` user info: the `PeerId.toInt64()` of the account to send the offline packet for.
    public static let requestOfflineAccountPeerIdKey = "accountPeerId"
    /// `requestOfflineNotification` user info: set when the request answers the server reporting the account online
    /// (`updateUserStatus` for the account itself); the `expires` of that online status, in server time.
    public static let requestOfflineServerOnlineExpiresKey = "serverOnlineExpires"
    /// The server reported an account offline (`updateUserStatus` for the account itself). User info: the account's
    /// `PeerId.toInt64()` under `requestOfflineAccountPeerIdKey` and the status's `was_online` under `serverOfflineWasOnlineKey`.
    public static let serverReportedOfflineNotification = Notification.Name("donutgram.ghost.serverReportedOffline")
    public static let serverOfflineWasOnlineKey = "serverOfflineWasOnline"
    /// The server reported the account's own status (`updateUserStatus` for the account itself), whichever session
    /// caused it. User info: the account's `PeerId.toInt64()` under `requestOfflineAccountPeerIdKey`, and either the
    /// online status's `expires` under `requestOfflineServerOnlineExpiresKey` or the offline status's `was_online`
    /// under `serverOfflineWasOnlineKey`.
    public static let serverReportedStatusNotification = Notification.Name("donutgram.presence.serverReportedStatus")
    public static let lastOnlineDidChangeNotification = Notification.Name("donutgram.presence.lastOnlineDidChange")
    /// The shadow ban list, the hidden blocked peers or a chat's «Показать скрытые» changed. Separate from
    /// didChangeNotification, which makes presence send account.updateStatus.
    public static let shadowBanDidChangeNotification = Notification.Name("donutgram.shadowBan.didChange")
    /// «Полупрозрачные удалённые» changed. Separate from didChangeNotification for the same reason.
    public static let deletedMessagesAppearanceDidChangeNotification = Notification.Name("donutgram.deletedMessages.appearanceDidChange")

    public enum TranscriptionBackend: String, CaseIterable {
        case telegram
        case apple
        /// Telegram while it can transcribe a message itself, Apple otherwise.
        case auto
    }

    public enum RoundVideoCamera: Int, CaseIterable {
        case front = 0
        case rear = 1
        case ask = 2
    }

    public enum ChannelJoinAction: Int, CaseIterable {
        case addToNews = 0
        case subscribe = 1
    }

    public enum ChannelBottomButton: Int, CaseIterable {
        case discuss = 0
        case mute = 1
        case hidden = 2
    }

    public struct MusicPlaybackExceptions: OptionSet {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let roundVideos = MusicPlaybackExceptions(rawValue: 1 << 0)
        public static let voiceRecording = MusicPlaybackExceptions(rawValue: 1 << 1)
        public static let voicePlayback = MusicPlaybackExceptions(rawValue: 1 << 2)
    }

    public enum DialogIdFormat: Int {
        case telegramApi = 0
        case botApi = 1
    }

    public enum ChatListTitleMode: Int, CaseIterable {
        case chats = 0
        case donutgram = 1
        case username = 2
        case nickname = 3
    }

    private enum Key {
        static let avatarShapesEnabled = "donutgram.appearance.avatarShapesEnabled"
        static let wideChannelPosts = "donutgram.channels.widePosts"
        static let channelBottomButton = "donutgram.channels.bottomButton"
        static let channelJoinAction = "donutgram.channels.joinAction"
        static let saveDeletedMessages = "donutgram.spy.saveDeletedMessages"
        static let semiTransparentDeletedMessages = "donutgram.spy.semiTransparentDeletedMessages"
        static let saveEditHistory = "donutgram.spy.saveEditHistory"
        static let saveViewOnceMedia = "donutgram.spy.saveViewOnceMedia"
        static let saveProtectedStories = "donutgram.spy.saveProtectedStories"
        static let bypassContentRestrictions = "donutgram.general.bypassContentRestrictions"
        static let anonymousStickerSending = "donutgram.chats.anonymousStickerSending"
        static let gifUnlock = "donutgram.general.gifUnlock"
        static let stickerUnlock = "donutgram.general.stickerUnlock"
        static let hideEmptyReplyDrafts = "donutgram.chats.hideEmptyReplyDrafts"
        static let animateColoredProfileAvatar = "donutgram.profiles.animateColoredAvatar"
        static let animatePlainProfileAvatar = "donutgram.profiles.animatePlainAvatar"
        static let keepBannedChats = "donutgram.general.keepBannedChats"
        static let saveInBotChats = "donutgram.spy.saveInBotChats"
        static let saveOwnDeletedMessages = "donutgram.spy.saveOwnDeletedMessages"
        static let showDisappearedGifts = "donutgram.spy.showDisappearedGifts"
        static let approximateLastSeen = "donutgram.spy.approximateLastSeen"
        static let approximateLastSeenStartedAt = "donutgram.spy.approximateLastSeenStartedAt"

        static let ghostModeEnabled = "donutgram.ghost.enabled"
        static let ghostConfirmOnlineActions = "donutgram.ghost.confirmOnlineActions"
        static let ghostReadMessages = "donutgram.ghost.readMessages"
        static let ghostReadStories = "donutgram.ghost.readStories"
        static let ghostSendOnline = "donutgram.ghost.sendOnline"
        static let ghostSendTyping = "donutgram.ghost.sendTyping"
        static let ghostAutomaticOffline = "donutgram.ghost.automaticOffline"
        static let ghostReadOnAction = "donutgram.ghost.readOnAction"
        static let ghostUseScheduledMessages = "donutgram.ghost.useScheduledMessages"
        static let ghostSendWithoutSound = "donutgram.ghost.sendWithoutSound"
        static let ghostSuggestForStories = "donutgram.ghost.suggestForStories"
        static let sendTelegramStatistics = "donutgram.privacy.sendTelegramStatistics"
        static let bypassForwardRestrictions = "donutgram.spy.bypassForwardRestrictions"
        static let allowProtectedScreenshots = "donutgram.spy.allowProtectedScreenshots"
        static let visualPhoneEnabled = "donutgram.profile.visualPhoneEnabled"
        static let visualPhoneNumber = "donutgram.profile.visualPhoneNumber"

        static let showProfileTab = "donutgram.appearance.showProfileTab"
        static let showContactsTab = "donutgram.appearance.showContactsTab"
        static let hideNewsTab = "donutgram.appearance.hideNewsTab"
        static let showCallsTab = "donutgram.appearance.showCallsTab"
        static let wideTabBar = "donutgram.appearance.wideTabBar"
        static let showProfileId = "donutgram.appearance.showProfileId"
        static let dialogIdFormat = "donutgram.appearance.dialogIdFormat"
        static let relativeOnlineTime = "donutgram.appearance.relativeOnlineTime"
        static let hidePhoneNumber = "donutgram.appearance.hidePhoneNumber"
        static let showDc = "donutgram.appearance.showDc"
        static let showRegistrationDate = "donutgram.appearance.showRegistrationDate"
        static let showChatCreationDate = "donutgram.appearance.showChatCreationDate"
        static let replaceInvisibleNames = "donutgram.appearance.replaceInvisibleNames"
        static let showMutualContact = "donutgram.appearance.showMutualContact"
        static let confirmCalls = "donutgram.appearance.confirmCalls"
        static let disableGiftStarsRedirect = "donutgram.appearance.disableGiftStarsRedirect"
        static let disableAds = "donutgram.appearance.disableAds"
        static let hideProxySponsor = "donutgram.appearance.hideProxySponsor"
        static let hideVerification = "donutgram.appearance.hideVerification"
        static let hidePremiumStatuses = "donutgram.appearance.hidePremiumStatuses"
        static let disableCustomBackgrounds = "donutgram.appearance.disableCustomBackgrounds"
        static let hideStories = "donutgram.appearance.hideStories"
        static let disableStoryCameraSwipe = "donutgram.appearance.disableStoryCameraSwipe"
        static let forceSnow = "donutgram.appearance.forceSnow"
        static let chatListHideStatus = "donutgram.chats.appearance.hideStatus"
        static let chatListHideEmojiStatus = "donutgram.chats.appearance.hideEmojiStatus"
        static let chatListCenteredTitle = "donutgram.chats.appearance.centeredTitle"
        static let neutralComposeButton = "donutgram.chats.appearance.neutralComposeButton"
        static let chatListHideSearch = "donutgram.chats.appearance.hideSearch"
        static let chatListFoldersAtBottom = "donutgram.chats.appearance.foldersAtBottom"
        static let chatListTitleMode = "donutgram.chats.appearance.titleMode"
        static let islandStyle = "donutgram.appearance.islandStyle"
        static let islandFollowsIcon = "donutgram.appearance.islandFollowsIcon"
        static let pickedAppIconName = "donutgram.appearance.pickedAppIconName"
        static let localPremiumPeerIds = "donutgram.other.localPremiumPeerIds"
        static let hideBlockedMessages = "donutgram.chats.hideBlockedMessages"
        static let shadowBannedPeerIds = "donutgram.spy.shadowBannedPeerIds"

        static let onlyAddedStickers = "donutgram.chats.onlyAddedStickers"
        static let infiniteRecentStickers = "donutgram.chats.infiniteRecentStickers"
        static let hidePaidReactions = "donutgram.chats.hidePaidReactions"
        static let hideTrendingStickers = "donutgram.chats.hideTrendingStickers"
        static let hideTrendingEmoji = "donutgram.chats.hideTrendingEmoji"
        static let hideAIFeatures = "donutgram.chats.hideAIFeatures"
        static let hidePhoneNumberInChatTitle = "donutgram.chats.hidePhoneNumberInTitle"
        static let disableProfileMusicAutoplay = "donutgram.media.disableProfileMusicAutoplay"
        static let gifScrubber = "donutgram.media.gifScrubber"
        static let hideBirthdayNotifications = "donutgram.appearance.hideBirthdayNotifications"
        static let hideViaBot = "donutgram.chats.hideViaBot"
        static let hideBotAutomation = "donutgram.chats.hideBotAutomation"
        static let removeLinkPreviews = "donutgram.chats.removeLinkPreviews"
        static let disableMediaAutoplay = "donutgram.chats.disableMediaAutoplay"
        static let disabledAutoplayMediaTypes = "donutgram.chats.disabledAutoplayMediaTypes"
        static let hiddenReactions = "donutgram.chats.hiddenReactions"
        static let removeMessageTails = "donutgram.chats.removeMessageTails"
        static let blurMessages = "donutgram.chats.blurMessages"
        static let hideShareButton = "donutgram.chats.hideShareButton"
        static let disableColoredReplies = "donutgram.chats.disableColoredReplies"
        static let showMessageSeconds = "donutgram.chats.showMessageSeconds"
        static let showForwardDate = "donutgram.chats.showForwardDate"
        static let transcriptionBackend = "donutgram.chats.transcriptionBackend"
        static let downloadTikTok = "donutgram.chats.downloadTikTok"
        static let downloadYouTubeShorts = "donutgram.chats.downloadYouTubeShorts"
        static let signDownloadedMedia = "donutgram.chats.signDownloadedMedia"
        static let forceBuiltInMicrophone = "donutgram.chats.forceBuiltInMicrophone"
        static let startRoundVideoWithRearCamera = "donutgram.chats.startRoundVideoWithRearCamera"
        static let roundVideoCamera = "donutgram.chats.roundVideoCamera"
        static let musicPlaybackExceptions = "donutgram.chats.musicPlaybackExceptions"
        static let rememberRoundVideoCamera = "donutgram.chats.rememberRoundVideoCamera"
        static let lastRoundVideoCamera = "donutgram.chats.lastRoundVideoCamera"
        static let roundVideoZoomSlider = "donutgram.chats.roundVideoZoomSlider"
        static let staticRoundVideoZoom = "donutgram.chats.staticRoundVideoZoom"
        static let roundVideoCountdown = "donutgram.chats.roundVideoCountdown"
        static let autoPause = "donutgram.chats.autoPause"
        static let doubleTapSeekSeconds = "donutgram.chats.doubleTapSeekSeconds"
        static let showPollResultsBeforeVoting = "donutgram.chats.showPollResultsBeforeVoting"
        static let hideServiceMessages = "donutgram.chats.hideServiceMessages"
        static let confirmReactionsInUnjoinedChats = "donutgram.chats.confirmReactionsInUnjoinedChats"
        static let confirmTelegramLinks = "donutgram.chats.confirmTelegramLinks"
        static let confirmChatPreviewEntry = "donutgram.chats.confirmChatPreviewEntry"
        static let showChannelForwardCount = "donutgram.chats.showChannelForwardCount"
        static let autoPauseMedia = "donutgram.chats.autoPauseMedia"
        static let editedIcon = "donutgram.chats.editedIcon"
        static let showOnlineIndicator = "donutgram.chats.showOnlineIndicator"
        static let hideGreetingSticker = "donutgram.chats.hideGreetingSticker"
        static let commaAfterMention = "donutgram.chats.commaAfterMention"
        static let unreadSwipe = "donutgram.chats.unreadSwipe"
        static let convertPrices = "donutgram.chats.convertPrices"
        static let scheduleDial = "donutgram.chats.scheduleDial"
        static let mediaPinch = "donutgram.chats.mediaPinch"
        static let favoriteVideos = "donutgram.chats.favoriteVideos"
        static let readerAvatars = "donutgram.chats.readerAvatars"
        static let mentionAvatars = "donutgram.chats.mentionAvatars"
        static let removePings = "donutgram.chats.removePings"
        // Removes the archive row entirely. Not the older "donutgram.chats.hideArchive": the stock
        // «Hide» used to set that one too, and it must not take the archive away after an update.
        static let hideArchive = "donutgram.chats.fullyHideArchive"
        static let hideGiftButton = "donutgram.chats.hideGiftButton"
        static let jumpToStartInChatMenu = "donutgram.chats.jumpToStartInChatMenu"
        static let downloadAcceleration = "donutgram.network.downloadAcceleration"
        static let accelerateUpload = "donutgram.network.accelerateUpload"
        static let showMediaTransferSpeed = "donutgram.media.showTransferSpeed"
        static let showVideoProcessingProgress = "donutgram.media.showVideoProcessingProgress"
    }

    private let defaults: UserDefaults
    private var preservationSettings: DGMessagePreservationSettings?

    public func configureMessagePreservation(appGroupName: String, isMainApp: Bool) {
        guard let sharedDefaults = UserDefaults(suiteName: appGroupName) else {
            return
        }
        self.preservationSettings = DGMessagePreservationSettings(
            sharedDefaults: sharedDefaults,
            legacyDefaults: self.defaults,
            migrateLegacyValues: isMainApp
        )
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if defaults.object(forKey: Key.avatarShapesEnabled) == nil {
            let configured = defaults.object(forKey: "donutgram.appearance.avatarShape") != nil
                || AvatarCategory.allCases.contains { defaults.object(forKey: $0.key) != nil }
                || defaults.bool(forKey: "donutgram.appearance.showAvatarInShapePicker")
            defaults.set(configured, forKey: Key.avatarShapesEnabled)
        }

        if defaults.bool(forKey: Key.approximateLastSeen) && defaults.object(forKey: Key.approximateLastSeenStartedAt) == nil {
            defaults.set(Int32(Date().timeIntervalSince1970), forKey: Key.approximateLastSeenStartedAt)
        }

        if defaults.object(forKey: Key.saveDeletedMessages) == nil {
            defaults.set(true, forKey: Key.saveDeletedMessages)
        }
        if defaults.object(forKey: Key.semiTransparentDeletedMessages) == nil {
            defaults.set(false, forKey: Key.semiTransparentDeletedMessages)
        }
        if defaults.object(forKey: Key.saveEditHistory) == nil {
            defaults.set(true, forKey: Key.saveEditHistory)
        }
        if defaults.object(forKey: Key.saveViewOnceMedia) == nil {
            defaults.set(false, forKey: Key.saveViewOnceMedia)
        }
        if defaults.object(forKey: Key.saveInBotChats) == nil {
            defaults.set(false, forKey: Key.saveInBotChats)
        }
        if defaults.object(forKey: Key.saveOwnDeletedMessages) == nil {
            defaults.set(true, forKey: Key.saveOwnDeletedMessages)
        }
        let enabledByDefault = [Key.ghostReadMessages, Key.ghostReadStories, Key.ghostSendOnline, Key.ghostSendTyping, Key.showContactsTab, Key.showCallsTab, Key.showProfileId]
        for key in enabledByDefault where defaults.object(forKey: key) == nil {
            defaults.set(true, forKey: key)
        }
    }

    public var saveDeletedMessages: Bool {
        get {
            return self.preservationSettings?.saveDeletedMessages ?? self.defaults.bool(forKey: Key.saveDeletedMessages)
        }
        set {
            self.defaults.set(newValue, forKey: Key.saveDeletedMessages)
            self.preservationSettings?.saveDeletedMessages = newValue
        }
    }

    public var semiTransparentDeletedMessages: Bool {
        get {
            return self.defaults.bool(forKey: Key.semiTransparentDeletedMessages)
        }
        set {
            if self.defaults.bool(forKey: Key.semiTransparentDeletedMessages) == newValue {
                return
            }
            self.defaults.set(newValue, forKey: Key.semiTransparentDeletedMessages)
            NotificationCenter.default.post(name: DGSimpleSettings.deletedMessagesAppearanceDidChangeNotification, object: self)
        }
    }

    public var saveEditHistory: Bool {
        get {
            return self.preservationSettings?.saveEditHistory ?? self.defaults.bool(forKey: Key.saveEditHistory)
        }
        set {
            self.defaults.set(newValue, forKey: Key.saveEditHistory)
            self.preservationSettings?.saveEditHistory = newValue
        }
    }

    public var saveViewOnceMedia: Bool {
        get {
            return self.preservationSettings?.saveViewOnceMedia ?? self.defaults.bool(forKey: Key.saveViewOnceMedia)
        }
        set {
            self.defaults.set(newValue, forKey: Key.saveViewOnceMedia)
            self.preservationSettings?.saveViewOnceMedia = newValue
        }
    }

    public var saveInBotChats: Bool {
        get {
            return self.preservationSettings?.saveInBotChats ?? self.defaults.bool(forKey: Key.saveInBotChats)
        }
        set {
            self.defaults.set(newValue, forKey: Key.saveInBotChats)
            self.preservationSettings?.saveInBotChats = newValue
        }
    }

    /// Whether the account's own messages are saved when they are deleted elsewhere.
    public var saveOwnDeletedMessages: Bool {
        get {
            return self.preservationSettings?.saveOwnDeletedMessages ?? self.defaults.bool(forKey: Key.saveOwnDeletedMessages)
        }
        set {
            self.defaults.set(newValue, forKey: Key.saveOwnDeletedMessages)
            self.preservationSettings?.saveOwnDeletedMessages = newValue
        }
    }

    public var showDisappearedGifts: Bool {
        get { bool(Key.showDisappearedGifts) }
        set { setBool(newValue, Key.showDisappearedGifts) }
    }

    public var saveProtectedStories: Bool {
        get { bool(Key.saveProtectedStories) }
        set { setBool(newValue, Key.saveProtectedStories) }
    }

    public enum AvatarCategory: String, CaseIterable {
        case people, bots, groups, channels, forums

        fileprivate var key: String {
            "donutgram.appearance.avatarShape." + self.rawValue
        }
    }

    public func avatarShape(for category: AvatarCategory) -> Int {
        if let value = self.defaults.object(forKey: category.key) as? Int {
            return value
        }
        if category == .forums && self.defaults.object(forKey: "donutgram.appearance.avatarShape") == nil {
            return 2
        }
        return self.avatarShape
    }

    public func setAvatarShape(_ value: Int, for category: AvatarCategory) {
        self.setInteger(value, category.key)
    }

    public var avatarShapesEnabled: Bool {
        get { bool(Key.avatarShapesEnabled) }
        set { setBool(newValue, Key.avatarShapesEnabled) }
    }

    public var showAvatarInShapePicker: Bool {
        get { bool("donutgram.appearance.showAvatarInShapePicker") }
        set { setBool(newValue, "donutgram.appearance.showAvatarInShapePicker") }
    }

    public func resetAvatarShapes() {
        self.defaults.set(false, forKey: Key.avatarShapesEnabled)
        for category in AvatarCategory.allCases {
            self.defaults.removeObject(forKey: category.key)
        }
        self.defaults.removeObject(forKey: "donutgram.appearance.avatarShape")
        self.defaults.removeObject(forKey: "donutgram.appearance.showAvatarInShapePicker")
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    public var avatarShape: Int {
        get { integer("donutgram.appearance.avatarShape") }
        set { setInteger(newValue, "donutgram.appearance.avatarShape") }
    }
    public var avatarGlow: Bool {
        get { bool("donutgram.appearance.avatarGlow") }
        set { setBool(newValue, "donutgram.appearance.avatarGlow") }
    }
    public var reactionGlow: Bool {
        get { bool("donutgram.appearance.reactionGlow") }
        set { setBool(newValue, "donutgram.appearance.reactionGlow") }
    }

    private func bool(_ key: String) -> Bool { self.defaults.bool(forKey: key) }
    private func setBool(_ value: Bool, _ key: String) {
        if self.defaults.object(forKey: key) != nil && self.defaults.bool(forKey: key) == value {
            return
        }
        self.defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }
    private func integer(_ key: String) -> Int { self.defaults.integer(forKey: key) }
    private func setInteger(_ value: Int, _ key: String) {
        if self.defaults.object(forKey: key) != nil && self.defaults.integer(forKey: key) == value { return }
        self.defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }
    private func string(_ key: String) -> String { self.defaults.string(forKey: key) ?? "" }
    private func setString(_ value: String, _ key: String) {
        if self.defaults.string(forKey: key) == value { return }
        self.defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    /// Asks for an offline packet after an action that shows the user online on the server, for the
    /// account with `accountPeerId` (`PeerId.toInt64()`) or for every account when it is nil.
    /// `serverOnlineExpires` is set when no action here is known: the server itself reported the account
    /// online until that time, which another session of the account may have caused.
    public func requestGhostOffline(accountPeerId: Int64? = nil, serverOnlineExpires: Int32? = nil) {
        guard self.ghostModeEnabled && self.ghostAutomaticOffline else { return }
        var userInfo: [AnyHashable: Any] = [:]
        if let accountPeerId {
            userInfo[DGSimpleSettings.requestOfflineAccountPeerIdKey] = accountPeerId
        }
        if let serverOnlineExpires {
            userInfo[DGSimpleSettings.requestOfflineServerOnlineExpiresKey] = serverOnlineExpires
        }
        NotificationCenter.default.post(name: DGSimpleSettings.requestOfflineNotification, object: self, userInfo: userInfo)
    }

    /// Tells ghost mode the server reported the account offline, for the account with `accountPeerId`
    /// (`PeerId.toInt64()`), last online at `wasOnline`. Does nothing unless ghost mode's automatic offline is on.
    public func reportGhostServerOffline(accountPeerId: Int64, wasOnline: Int32) {
        guard self.ghostModeEnabled && self.ghostAutomaticOffline else { return }
        NotificationCenter.default.post(name: DGSimpleSettings.serverReportedOfflineNotification, object: self, userInfo: [
            DGSimpleSettings.requestOfflineAccountPeerIdKey: accountPeerId,
            DGSimpleSettings.serverOfflineWasOnlineKey: wasOnline
        ])
    }

    /// Tells presence the server reported the status of the account with `accountPeerId` (`PeerId.toInt64()`):
    /// online until `onlineExpires`, or offline since `wasOnline`. The own profile shows it while ghost mode hides
    /// online, so another client's online is not lost. Does nothing otherwise.
    public func reportServerStatus(accountPeerId: Int64, onlineExpires: Int32? = nil, wasOnline: Int32? = nil) {
        guard self.ghostHidesOnline else { return }
        var userInfo: [AnyHashable: Any] = [DGSimpleSettings.requestOfflineAccountPeerIdKey: accountPeerId]
        if let onlineExpires {
            userInfo[DGSimpleSettings.requestOfflineServerOnlineExpiresKey] = onlineExpires
        }
        if let wasOnline {
            userInfo[DGSimpleSettings.serverOfflineWasOnlineKey] = wasOnline
        }
        NotificationCenter.default.post(name: DGSimpleSettings.serverReportedStatusNotification, object: self, userInfo: userInfo)
    }

    public var ghostModeEnabled: Bool {
        get {
            return bool(Key.ghostModeEnabled)
        }
        set {
            // Match AyuGram's master toggle: enabling ghost mode immediately
            // enables every privacy guard unless the user changes it afterwards.
            // This also makes upgrading from the old permissive defaults safe.
            ghostReadMessages = !newValue
            ghostReadStories = !newValue
            ghostSendOnline = !newValue
            ghostSendTyping = !newValue
            ghostAutomaticOffline = newValue
            setBool(newValue, Key.ghostModeEnabled)
        }
    }
    public var ghostReadMessages: Bool { get { bool(Key.ghostReadMessages) } set { setBool(newValue, Key.ghostReadMessages) } }
    public var ghostReadStories: Bool { get { bool(Key.ghostReadStories) } set { setBool(newValue, Key.ghostReadStories) } }
    public var ghostSendOnline: Bool { get { bool(Key.ghostSendOnline) } set { setBool(newValue, Key.ghostSendOnline) } }
    public var ghostSendTyping: Bool { get { bool(Key.ghostSendTyping) } set { setBool(newValue, Key.ghostSendTyping) } }
    public var ghostAutomaticOffline: Bool { get { bool(Key.ghostAutomaticOffline) } set { setBool(newValue, Key.ghostAutomaticOffline) } }
    public var ghostHidesOnline: Bool {
        return ghostModeEnabled && (!ghostSendOnline || ghostAutomaticOffline)
    }
    public var ghostConfirmOnlineActions: Bool {
        get { self.defaults.object(forKey: Key.ghostConfirmOnlineActions) == nil || bool(Key.ghostConfirmOnlineActions) }
        set { setBool(newValue, Key.ghostConfirmOnlineActions) }
    }
    public var shouldConfirmGhostOnlineAction: Bool {
        return self.ghostConfirmOnlineActions && self.ghostHidesOnline
    }
    public var ghostReadOnAction: Bool { get { bool(Key.ghostReadOnAction) } set { setBool(newValue, Key.ghostReadOnAction) } }
    public var ghostUseScheduledMessages: Bool { get { bool(Key.ghostUseScheduledMessages) } set { setBool(newValue, Key.ghostUseScheduledMessages) } }
    public var ghostSendWithoutSound: Int { get { integer(Key.ghostSendWithoutSound) } set { setInteger(newValue, Key.ghostSendWithoutSound) } }
    public var ghostSuggestForStories: Bool { get { bool(Key.ghostSuggestForStories) } set { setBool(newValue, Key.ghostSuggestForStories) } }
    /// App analytics, service logs and call quality data for Telegram. Off by default.
    public var sendTelegramStatistics: Bool { get { bool(Key.sendTelegramStatistics) } set { setBool(newValue, Key.sendTelegramStatistics) } }
    /// The card on top of «Настройки Donutgram» that says the settings are now in sections, once it is closed.
    public var bypassForwardRestrictions: Bool { get { bool(Key.bypassForwardRestrictions) } set { setBool(newValue, Key.bypassForwardRestrictions) } }
    /// Content of chats, groups and channels that forbid copying stays visible on screenshots and screen
    /// recordings. Secret chats and media with a timer stay hidden. On until switched off.
    public var allowProtectedScreenshots: Bool {
        get { self.defaults.object(forKey: Key.allowProtectedScreenshots) == nil ? true : bool(Key.allowProtectedScreenshots) }
        set { setBool(newValue, Key.allowProtectedScreenshots) }
    }
    public var visualPhoneEnabled: Bool { get { bool(Key.visualPhoneEnabled) } set { setBool(newValue, Key.visualPhoneEnabled) } }
    public var visualPhoneNumber: String { get { string(Key.visualPhoneNumber) } set { setString(newValue, Key.visualPhoneNumber) } }

    private func accountKey(_ suffix: String, accountId: Int64) -> String {
        return "donutgram.profile.\(accountId).\(suffix)"
    }

    public var stickerSize: Int {
        get {
            let key = "donutgram.chats.stickers.size"
            return defaults.object(forKey: key) == nil ? 11 : min(20, max(1, integer(key)))
        }
        set { setInteger(min(20, max(1, newValue)), "donutgram.chats.stickers.size") }
    }
    public var stickerScale: Double {
        let size = Double(stickerSize)
        return size <= 11 ? 0.25 + (size - 1) * 0.075 : 1.0 + (size - 11) / 12.0
    }
    public var hideStickerTime: Bool {
        get { bool("donutgram.chats.stickers.hideTime") }
        set { setBool(newValue, "donutgram.chats.stickers.hideTime") }
    }
    // Sticker reply decorations: colors = 1, emoji/pattern = 2, background = 4.
    public var stickerReplyOptions: Int {
        get {
            let key = "donutgram.chats.stickers.replyOptions"
            return defaults.object(forKey: key) == nil ? 7 : integer(key) & 7
        }
        set { setInteger(newValue & 7, "donutgram.chats.stickers.replyOptions") }
    }
    public var hideStickerReplyColors: Bool {
        get { stickerReplyOptions & 1 == 0 }
        set { stickerReplyOptions = newValue ? stickerReplyOptions & ~1 : stickerReplyOptions | 1 }
    }
    public var hideStickerReplyEmoji: Bool {
        get { stickerReplyOptions & 2 == 0 }
        set { stickerReplyOptions = newValue ? stickerReplyOptions & ~2 : stickerReplyOptions | 2 }
    }
    public var hideStickerReplyBackground: Bool {
        get { stickerReplyOptions & 4 == 0 }
        set { stickerReplyOptions = newValue ? stickerReplyOptions & ~4 : stickerReplyOptions | 4 }
    }
    public var hidePremiumReplyEmoji: Bool {
        get { bool("donutgram.chats.hidePremiumReplyEmoji") }
        set { setBool(newValue, "donutgram.chats.hidePremiumReplyEmoji") }
    }
    public func replyDecorationOptions(isSticker: Bool) -> Int {
        let options = isSticker ? stickerReplyOptions : 7
        return hidePremiumReplyEmoji ? options & ~2 : options
    }
    public func mentionSuffix(isBot: Bool) -> String {
        return commaAfterMention && !isBot ? ", " : " "
    }
    public var messagePreviewConfiguration: DGMessagePreviewConfiguration {
        return DGMessagePreviewConfiguration(removeTails: removeMessageTails, showSeconds: showMessageSeconds, disableReplyColors: disableColoredReplies, editedIcon: editedIcon, hidePremiumEmoji: hidePremiumReplyEmoji, mentionComma: commaAfterMention, mentionAvatars: mentionAvatars, forwardDate: showForwardDate)
    }

    public var stickerShape: Int {
        get { min(2, max(0, integer("donutgram.chats.stickers.shape"))) }
        set { setInteger(min(2, max(0, newValue)), "donutgram.chats.stickers.shape") }
    }
    public var stickerCornerRadius: Double {
        switch stickerShape {
        case 1: return 12.0
        case 2: return 22.0
        default: return 0.0
        }
    }
    public var hideStickerChecks: Bool {
        get { bool("donutgram.chats.stickers.hideChecks") }
        set { setBool(newValue, "donutgram.chats.stickers.hideChecks") }
    }

    public func lastOnlineTimestamp(accountId: Int64) -> Int32? {
        let value = integer(accountKey("lastOnlineTimestamp", accountId: accountId))
        guard value > 0, let timestamp = Int32(exactly: value) else { return nil }
        return timestamp
    }

    public func setLastOnlineTimestamp(_ timestamp: Int32, accountId: Int64) {
        let key = accountKey("lastOnlineTimestamp", accountId: accountId)
        guard timestamp > 0, integer(key) != Int(timestamp) else { return }
        self.defaults.set(Int(timestamp), forKey: key)
        // Presence updates must not trigger another account.updateStatus request.
        NotificationCenter.default.post(name: DGSimpleSettings.lastOnlineDidChangeNotification, object: self)
    }

    /// Device-local, account-specific; does not change Telegram verification or warnings.
    public func visualLabel(accountId: Int64) -> DGVisualLabel {
        return DGVisualLabel(rawValue: string(accountKey("visualLabel", accountId: accountId))) ?? .none
    }

    public func setVisualLabel(_ label: DGVisualLabel, accountId: Int64) {
        setString(label.rawValue, accountKey("visualLabel", accountId: accountId))
    }

    public func localVerification(accountId: Int64) -> DGLocalVerification {
        return DGLocalVerification(rawValue: string(accountKey("localVerification", accountId: accountId))) ?? .none
    }

    public func setLocalVerification(_ verification: DGLocalVerification, accountId: Int64) {
        setString(verification.rawValue, accountKey("localVerification", accountId: accountId))
    }

    public func localVerificationIcon(_ verification: DGLocalVerification) -> Int64? {
        return verification.details?.iconFileId
    }

    public func localVerificationDetails(_ verification: DGLocalVerification) -> DGLocalVerificationDetails? {
        return verification.details
    }

    public var hideProxySponsor: Bool { get { bool(Key.hideProxySponsor) } set { setBool(newValue, Key.hideProxySponsor) } }
    public var roundVideoCountdown: Bool { get { bool(Key.roundVideoCountdown) } set { setBool(newValue, Key.roundVideoCountdown) } }

    /// Until when (server time) the server shows the account online, as it last reported. Nil once it reports
    /// the account offline, an offline packet sent here has been acknowledged, or ghost mode stops hiding online.
    public func serverOnlineUntil(accountId: Int64) -> Int32? {
        let value = integer(accountKey("serverOnlineUntil", accountId: accountId))
        guard value > 0, let timestamp = Int32(exactly: value) else { return nil }
        return timestamp
    }

    public func setServerOnlineUntil(_ timestamp: Int32?, accountId: Int64) {
        let key = accountKey("serverOnlineUntil", accountId: accountId)
        let value = timestamp.flatMap { $0 > 0 ? Int($0) : nil } ?? 0
        guard integer(key) != value else { return }
        if value == 0 {
            self.defaults.removeObject(forKey: key)
        } else {
            self.defaults.set(value, forKey: key)
        }
        NotificationCenter.default.post(name: DGSimpleSettings.lastOnlineDidChangeNotification, object: self)
    }

    public func visualProfileId(accountId: Int64) -> String {
        return string(accountKey("visualProfileId", accountId: accountId))
    }

    public func visualWalletBalanceText(accountId: Int64) -> String {
        return string(accountKey("visualWalletBalance", accountId: accountId))
    }

    public func visualWalletBalance(accountId: Int64) -> Int64? {
        return donutgramParseVisualWalletBalance(self.visualWalletBalanceText(accountId: accountId))
    }

    public func setVisualWalletBalanceText(_ text: String, accountId: Int64) {
        setString(text, accountKey("visualWalletBalance", accountId: accountId))
    }

    public func setVisualProfileId(_ value: String, accountId: Int64) {
        setString(value.trimmingCharacters(in: .whitespacesAndNewlines), accountKey("visualProfileId", accountId: accountId))
    }

    public func visualRatingLevel(accountId: Int64) -> Int? {
        let key = accountKey("visualRatingLevel", accountId: accountId)
        guard self.defaults.object(forKey: key) != nil else { return nil }
        let level = self.defaults.integer(forKey: key)
        return (1 ... 100).contains(level) ? level : nil
    }

    public func setVisualRatingLevel(_ level: Int?, accountId: Int64) {
        let key = accountKey("visualRatingLevel", accountId: accountId)
        if let level, (1 ... 100).contains(level) {
            self.defaults.set(level, forKey: key)
        } else {
            self.defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    public func visualUsernames(accountId: Int64) -> [DGVisualUsername] {
        let key = accountKey("visualUsernames", accountId: accountId)
        guard let data = self.defaults.data(forKey: key),
              let result = try? JSONDecoder().decode([DGVisualUsername].self, from: data) else { return [] }
        return result
    }

    public func setVisualUsernames(_ usernames: [DGVisualUsername], accountId: Int64) {
        guard let data = try? JSONEncoder().encode(usernames) else { return }
        self.defaults.set(data, forKey: accountKey("visualUsernames", accountId: accountId))
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    public func updateVisualUsernames(_ text: String, accountId: Int64) {
        let previous = visualUsernames(accountId: accountId)
        var result: [DGVisualUsername] = []
        var seen = Set<String>()
        for part in text.components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let name = part.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            let key = name.lowercased()
            guard !name.isEmpty, name.range(of: "^[A-Za-z][A-Za-z0-9_]{4,31}$", options: .regularExpression) != nil, seen.insert(key).inserted else { continue }
            if var existing = previous.first(where: { $0.name.lowercased() == key }) {
                existing.name = name
                result.append(existing)
            } else {
                result.append(DGVisualUsername(name: name, isActive: true))
            }
        }
        setVisualUsernames(result, accountId: accountId)
    }

    public func setVisualUsernameActive(_ name: String, isActive: Bool, accountId: Int64) {
        var usernames = visualUsernames(accountId: accountId)
        guard let index = usernames.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        usernames[index].isActive = isActive
        setVisualUsernames(usernames, accountId: accountId)
    }

    public func visualUsernameOrder(accountId: Int64) -> [String] {
        return self.defaults.stringArray(forKey: accountKey("visualUsernameOrder", accountId: accountId)) ?? []
    }

    public func setVisualUsernameOrder(_ order: [String], accountId: Int64) {
        self.defaults.set(order, forKey: accountKey("visualUsernameOrder", accountId: accountId))
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    public var showProfileTab: Bool { get { bool(Key.showProfileTab) } set { setBool(newValue, Key.showProfileTab) } }
    public var showContactsTab: Bool { get { bool(Key.showContactsTab) } set { setBool(newValue, Key.showContactsTab) } }
    public var showNewsTab: Bool { get { !bool(Key.hideNewsTab) } set { setBool(!newValue, Key.hideNewsTab) } }
    public var showCallsTab: Bool { get { bool(Key.showCallsTab) } set { setBool(newValue, Key.showCallsTab) } }
    public var wideChannelPosts: Bool { get { bool(Key.wideChannelPosts) } set { setBool(newValue, Key.wideChannelPosts) } }
    public var channelJoinAction: ChannelJoinAction {
        get { ChannelJoinAction(rawValue: self.defaults.integer(forKey: Key.channelJoinAction)) ?? .addToNews }
        set { setInteger(newValue.rawValue, Key.channelJoinAction) }
    }
    public var channelBottomButton: ChannelBottomButton {
        get { ChannelBottomButton(rawValue: (self.defaults.object(forKey: Key.channelBottomButton) as? Int) ?? 1) ?? .mute }
        set { setInteger(newValue.rawValue, Key.channelBottomButton) }
    }
    public var tabBarLayout: DGTabBarLayout {
        return DGTabBarLayout(profile: showProfileTab, contacts: showContactsTab, calls: showCallsTab, wide: wideTabBar, news: showNewsTab)
    }
    public var wideTabBar: Bool { get { bool(Key.wideTabBar) } set { setBool(newValue, Key.wideTabBar) } }
    public var showProfileId: Bool { get { bool(Key.showProfileId) } set { setBool(newValue, Key.showProfileId) } }
    public var dialogIdFormat: DialogIdFormat { get { DialogIdFormat(rawValue: integer(Key.dialogIdFormat)) ?? .telegramApi } set { setInteger(newValue.rawValue, Key.dialogIdFormat) } }
    public var relativeOnlineTime: Bool { get { bool(Key.relativeOnlineTime) } set { setBool(newValue, Key.relativeOnlineTime) } }
    public var approximateLastSeen: Bool {
        get { bool(Key.approximateLastSeen) }
        set {
            guard newValue != self.approximateLastSeen else {
                return
            }
            if newValue {
                self.defaults.set(Int32(Date().timeIntervalSince1970), forKey: Key.approximateLastSeenStartedAt)
            } else {
                self.defaults.removeObject(forKey: Key.approximateLastSeenStartedAt)
            }
            setBool(newValue, Key.approximateLastSeen)
        }
    }
    public var approximateLastSeenStartedAt: Int32? {
        guard self.approximateLastSeen, self.defaults.object(forKey: Key.approximateLastSeenStartedAt) != nil else {
            return nil
        }
        return Int32(clamping: self.defaults.integer(forKey: Key.approximateLastSeenStartedAt))
    }
    public var hidePhoneNumber: Bool { get { bool(Key.hidePhoneNumber) } set { setBool(newValue, Key.hidePhoneNumber) } }
    public var showDc: Bool { get { bool(Key.showDc) } set { setBool(newValue, Key.showDc) } }
    public var showRegistrationDate: Bool { get { bool(Key.showRegistrationDate) } set { setBool(newValue, Key.showRegistrationDate) } }
    public var showChatCreationDate: Bool { get { bool(Key.showChatCreationDate) } set { setBool(newValue, Key.showChatCreationDate) } }
    public var replaceInvisibleNames: Bool {
        get { (self.defaults.object(forKey: Key.replaceInvisibleNames) as? Bool) ?? true }
        set { setBool(newValue, Key.replaceInvisibleNames) }
    }

    public var showMutualContact: Bool { get { bool(Key.showMutualContact) } set { setBool(newValue, Key.showMutualContact) } }
    public var confirmCalls: Bool { get { bool(Key.confirmCalls) } set { setBool(newValue, Key.confirmCalls) } }
    public var disableGiftStarsRedirect: Bool { get { bool(Key.disableGiftStarsRedirect) } set { setBool(newValue, Key.disableGiftStarsRedirect) } }
    public var disableAds: Bool { get { bool(Key.disableAds) } set { setBool(newValue, Key.disableAds) } }
    /// Presentation only; «Оформление → Скрыть верификацию». Off by default.
    public var hideVerification: Bool { get { bool(Key.hideVerification) } set { setBool(newValue, Key.hideVerification) } }

    public var hidePremiumStatuses: Bool { get { bool(Key.hidePremiumStatuses) } set { setBool(newValue, Key.hidePremiumStatuses) } }
    public var disableCustomBackgrounds: Bool { get { bool(Key.disableCustomBackgrounds) } set { setBool(newValue, Key.disableCustomBackgrounds) } }
    public var hideStories: Bool { get { bool(Key.hideStories) } set { setBool(newValue, Key.hideStories) } }
    /// «Оформление → Отключить камеру по свайпу»: a swipe to the right on the chat list, and pulling the stories row
    /// past its start, no longer open the story camera. Other ways to post a story are unchanged. Off by default.
    public var disableStoryCameraSwipe: Bool { get { bool(Key.disableStoryCameraSwipe) } set { setBool(newValue, Key.disableStoryCameraSwipe) } }
    public var forceSnow: Bool { get { bool(Key.forceSnow) } set { setBool(newValue, Key.forceSnow) } }
    /// No «Соединение…», «Обновление…» or «Ожидание сети…» with a spinner in the chat list title: it keeps its text.
    public var chatListHideStatus: Bool { get { bool(Key.chatListHideStatus) } set { setBool(newValue, Key.chatListHideStatus) } }
    /// No emoji status or Premium star next to the chat list title.
    public var chatListHideEmojiStatus: Bool { get { bool(Key.chatListHideEmojiStatus) } set { setBool(newValue, Key.chatListHideEmojiStatus) } }
    public var chatListCenteredTitle: Bool { get { bool(Key.chatListCenteredTitle) } set { setBool(newValue, Key.chatListCenteredTitle) } }
    public var neutralComposeButton: Bool { get { bool(Key.neutralComposeButton) } set { setBool(newValue, Key.neutralComposeButton) } }
    public var chatListHideSearch: Bool { get { bool(Key.chatListHideSearch) } set { setBool(newValue, Key.chatListHideSearch) } }
    public var chatListFoldersAtBottom: Bool { get { bool(Key.chatListFoldersAtBottom) } set { setBool(newValue, Key.chatListFoldersAtBottom) } }
    public var chatListTitleMode: ChatListTitleMode {
        get { ChatListTitleMode(rawValue: integer(Key.chatListTitleMode)) ?? .chats }
        set { setInteger(newValue.rawValue, Key.chatListTitleMode) }
    }
    /// An app icon and the island that goes with it: the badge under the notch or the Dynamic Island,
    /// seen on screenshots and screen recordings.
    public struct AppMark {
        /// The caption in both pickers.
        public let title: String
        /// The alternate icon's name (Telegram/Telegram-iOS/<name>.alticon); nil is the default icon.
        public let iconName: String?
        /// The island image in TelegramUI's asset catalog.
        public let islandAssetName: String
    }
    /// Every icon with its island, in picker order, the default icon first. An alternate icon must also be listed
    /// in Telegram/BUILD (alternate_icon_folders) and in both Telegram/Telegram-iOS/AlternateIcons*.plist.
    public static let appMarks: [AppMark] = [
        AppMark(title: "Основной", iconName: nil, islandAssetName: "Components/AppBadge"),
        AppMark(title: "Кольцо", iconName: "DgRing", islandAssetName: "Components/IslandRing"),
        AppMark(title: "Надкушенный", iconName: "DgBitten", islandAssetName: "Components/IslandBitten"),
        AppMark(title: "Пончик-чат", iconName: "DgChat", islandAssetName: "Components/IslandChat"),
        AppMark(title: "Сердечко", iconName: "DgHeart", islandAssetName: "Components/IslandHeart"),
        AppMark(title: "Мордочка", iconName: "DgKawaii", islandAssetName: "Components/IslandKawaii"),
        AppMark(title: "Свинопончик", iconName: "DgPigDonut", islandAssetName: "Components/IslandPigDonut"),
        AppMark(title: "Пиксель", iconName: "DgPixel", islandAssetName: "Components/IslandPixel"),
        AppMark(title: "3D", iconName: "DgDonut3D", islandAssetName: "Components/IslandDonut3D"),
        AppMark(title: "Планета", iconName: "DgPlanet", islandAssetName: "Components/IslandPlanet"),
        AppMark(title: "Самолётик", iconName: "DgPlane", islandAssetName: "Components/IslandPlane"),
        AppMark(title: "Глазурь", iconName: "DgDrip", islandAssetName: "Components/IslandDrip"),
        AppMark(title: "Перспектива", iconName: "DgPerspective", islandAssetName: "Components/IslandPerspective"),
        AppMark(title: "Стикер", iconName: "DgSticker", islandAssetName: "Components/IslandSticker"),
        AppMark(title: "Котопончик", iconName: "DgCatDonut", islandAssetName: "Components/IslandCatDonut"),
        AppMark(title: "Хром", iconName: "DgChrome", islandAssetName: "Components/IslandChrome"),
        AppMark(title: "Стекло", iconName: "DgGlassDonut", islandAssetName: "Components/IslandGlassDonut"),
        AppMark(title: "Призрак", iconName: "DgGhost", islandAssetName: "Components/IslandGhost"),
        AppMark(title: "Кофе", iconName: "DgCoffee", islandAssetName: "Components/IslandCoffee"),
        AppMark(title: "Акварель", iconName: "DgWatercolor", islandAssetName: "Components/IslandWatercolor"),
        AppMark(title: "Бойкиссер", iconName: "DgKisser", islandAssetName: "Components/IslandKisser"),
        AppMark(title: "Бойкиссер 2", iconName: "DgKisserRed", islandAssetName: "Components/IslandKisserRed"),
        AppMark(title: "Котик", iconName: "DgCat", islandAssetName: "Components/IslandCat"),
        AppMark(title: "Бахафон", iconName: "DgBahafon", islandAssetName: "Components/IslandBahafon"),
        AppMark(title: "Котик-шпион", iconName: "DgCatSpy", islandAssetName: "Components/IslandCatSpy"),
        AppMark(title: "Утя", iconName: "DgUtya", islandAssetName: "Components/IslandUtya")
    ]
    /// The mark of an app icon (`UIApplication.alternateIconName`, nil for the default icon); an unknown name gets the default.
    public static func appMarkIndex(iconName: String?) -> Int {
        return DGSimpleSettings.appMarks.firstIndex(where: { $0.iconName == iconName }) ?? 0
    }
    /// The app icon last set from the app, as `UIApplication.alternateIconName` names it (nil for the default icon).
    /// On the phone iOS doesn't report the icon back after a change, so the app keeps it here.
    public var pickedAppIconName: String? {
        get { self.defaults.string(forKey: Key.pickedAppIconName).flatMap { $0.isEmpty ? nil : $0 } }
        set { self.defaults.set(newValue ?? "", forKey: Key.pickedAppIconName) }
    }
    /// False until the icon is first changed from the app in this install.
    public var hasPickedAppIcon: Bool {
        return self.defaults.object(forKey: Key.pickedAppIconName) != nil
    }
    /// Index into `appMarks` of the island picked by hand, shown while `islandFollowsIcon` is off; 0 is the standard badge.
    public var islandStyle: Int {
        get { min(max(integer(Key.islandStyle), 0), DGSimpleSettings.appMarks.count - 1) }
        set { setInteger(min(max(newValue, 0), DGSimpleSettings.appMarks.count - 1), Key.islandStyle) }
    }
    /// «Остров как у иконки»: the island is the current app icon's pair. On by default.
    public var islandFollowsIcon: Bool {
        get { self.defaults.object(forKey: Key.islandFollowsIcon) == nil ? true : bool(Key.islandFollowsIcon) }
        set { setBool(newValue, Key.islandFollowsIcon) }
    }
    /// Index into `appMarks` of the island shown with the given app icon.
    public func islandMarkIndex(iconName: String?) -> Int {
        return self.islandFollowsIcon ? DGSimpleSettings.appMarkIndex(iconName: iconName) : self.islandStyle
    }

    public func localPremium(accountId: Int64) -> Bool {
        return self.defaults.stringArray(forKey: Key.localPremiumPeerIds)?.contains(String(accountId)) ?? false
    }
    public func setLocalPremium(_ enabled: Bool, accountId: Int64) {
        var ids = Set(self.defaults.stringArray(forKey: Key.localPremiumPeerIds) ?? [])
        if enabled { ids.insert(String(accountId)) } else { ids.remove(String(accountId)) }
        self.defaults.set(Array(ids).sorted(), forKey: Key.localPremiumPeerIds)
        NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
    }

    private let shadowBanLock = NSLock()
    private var shadowBanCache: Set<Int64>?
    private var shadowBanRevealedChats = Set<Int64>()

    // Call with shadowBanLock held.
    private func shadowBanIdsLocked() -> Set<Int64> {
        if let cache = self.shadowBanCache {
            return cache
        }
        let stored = Set((self.defaults.stringArray(forKey: Key.shadowBannedPeerIds) ?? []).compactMap { Int64($0) })
        self.shadowBanCache = stored
        return stored
    }

    /// Peers in the shadow ban, as `PeerId.toInt64()`, for every account: their messages are hidden in groups, channels and comments.
    public var shadowBannedPeerIds: Set<Int64> {
        self.shadowBanLock.lock()
        defer { self.shadowBanLock.unlock() }
        return self.shadowBanIdsLocked()
    }

    /// Whether anything is hidden: a shadow-banned peer, or blocked peers with «Скрывать сообщения заблокированных» on.
    public var hasShadowBans: Bool {
        return !self.shadowBannedPeerIds.isEmpty || !self.hiddenBlockedPeerIds.isEmpty
    }

    public func isShadowBanned(_ peerId: Int64) -> Bool {
        return self.shadowBannedPeerIds.contains(peerId)
    }

    public func setShadowBanned(_ banned: Bool, peerId: Int64) {
        self.shadowBanLock.lock()
        var ids = self.shadowBanIdsLocked()
        let changed: Bool
        if banned {
            changed = ids.insert(peerId).inserted
        } else {
            changed = ids.remove(peerId) != nil
        }
        if changed {
            self.shadowBanCache = ids
            self.defaults.set(ids.map { String($0) }.sorted(), forKey: Key.shadowBannedPeerIds)
        }
        self.shadowBanLock.unlock()
        if changed {
            NotificationCenter.default.post(name: DGSimpleSettings.shadowBanDidChangeNotification, object: self)
        }
    }

    /// Chats where «Показать скрытые» is on, as `PeerId.toInt64()`: in memory only, until the app restarts.
    public var shadowBanRevealedChatIds: Set<Int64> {
        self.shadowBanLock.lock()
        defer { self.shadowBanLock.unlock() }
        return self.shadowBanRevealedChats
    }

    public func isShadowBanRevealed(chatPeerId: Int64) -> Bool {
        return self.shadowBanRevealedChatIds.contains(chatPeerId)
    }

    public func setShadowBanRevealed(_ revealed: Bool, chatPeerId: Int64) {
        self.shadowBanLock.lock()
        let changed: Bool
        if revealed {
            changed = self.shadowBanRevealedChats.insert(chatPeerId).inserted
        } else {
            changed = self.shadowBanRevealedChats.remove(chatPeerId) != nil
        }
        self.shadowBanLock.unlock()
        if changed {
            NotificationCenter.default.post(name: DGSimpleSettings.shadowBanDidChangeNotification, object: self)
        }
    }

    private let blockedPeersLock = NSLock()
    private var blockedPeersCache: [Int64: Set<Int64>] = [:]
    private var blockedPeersShownAccountId: Int64?

    private func blockedPeersKey(accountId: Int64) -> String {
        return "donutgram.blockedPeers.\(accountId)"
    }

    // Call with blockedPeersLock held.
    private func blockedPeerIdsLocked(accountId: Int64) -> Set<Int64> {
        if let cached = self.blockedPeersCache[accountId] {
            return cached
        }
        let stored = Set((self.defaults.stringArray(forKey: self.blockedPeersKey(accountId: accountId)) ?? []).compactMap { Int64($0) })
        self.blockedPeersCache[accountId] = stored
        return stored
    }

    /// The peers an account blocked, as `PeerId.toInt64()`, bots left out. TelegramCore keeps the list: the whole of it
    /// from the server once per launch while «Скрывать сообщения заблокированных» is on, then every block and unblock.
    public func blockedPeerIds(accountId: Int64) -> Set<Int64> {
        self.blockedPeersLock.lock()
        defer { self.blockedPeersLock.unlock() }
        return self.blockedPeerIdsLocked(accountId: accountId)
    }

    /// The blocked peers to hide: those of the account the app shows, while «Скрывать сообщения заблокированных» is on.
    public var hiddenBlockedPeerIds: Set<Int64> {
        if !self.hideBlockedMessages {
            return []
        }
        self.blockedPeersLock.lock()
        defer { self.blockedPeersLock.unlock() }
        guard let accountId = self.blockedPeersShownAccountId else {
            return []
        }
        return self.blockedPeerIdsLocked(accountId: accountId)
    }

    /// The account the app shows, whose blocked peers are hidden. Set when its interface is created.
    public func setBlockedPeersShownAccountId(_ accountId: Int64) {
        self.blockedPeersLock.lock()
        let changed = self.blockedPeersShownAccountId != accountId
        self.blockedPeersShownAccountId = accountId
        self.blockedPeersLock.unlock()
        if changed && self.hideBlockedMessages {
            self.postBlockedPeersChange()
        }
    }

    /// Replaces an account's blocked peers, e.g. with the whole list from the server.
    public func setBlockedPeerIds(_ peerIds: Set<Int64>, accountId: Int64) {
        self.updateBlockedPeerIds(accountId: accountId, { ids in
            ids = peerIds
        })
    }

    /// One peer blocked or unblocked by an account.
    public func setPeerBlocked(_ blocked: Bool, peerId: Int64, accountId: Int64) {
        self.updateBlockedPeerIds(accountId: accountId, { ids in
            if blocked {
                ids.insert(peerId)
            } else {
                ids.remove(peerId)
            }
        })
    }

    private func updateBlockedPeerIds(accountId: Int64, _ update: (inout Set<Int64>) -> Void) {
        self.blockedPeersLock.lock()
        let previous = self.blockedPeerIdsLocked(accountId: accountId)
        var ids = previous
        update(&ids)
        let changed = ids != previous
        if changed {
            self.blockedPeersCache[accountId] = ids
            self.defaults.set(ids.map { String($0) }.sorted(), forKey: self.blockedPeersKey(accountId: accountId))
        }
        let isShown = self.blockedPeersShownAccountId == accountId
        self.blockedPeersLock.unlock()
        if changed && isShown && self.hideBlockedMessages {
            self.postBlockedPeersChange()
        }
    }

    // TelegramCore changes the blocked peers on its own queues; the hidden-message filters are told on the main one.
    private func postBlockedPeersChange() {
        let post = {
            NotificationCenter.default.post(name: DGSimpleSettings.shadowBanDidChangeNotification, object: self)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }

    /// A chat that ghost mode read only on this device: the server, and so the senders, still
    /// see it unread. Stored per account (`PeerId.toInt64()` keys) by TelegramCore, together
    /// with the server's read state the local read was made on top of.
    public struct GhostLocalRead: Equatable {
        /// Read here up to this id.
        public var maxIncomingReadId: Int32
        /// The server's read state.
        public var serverMaxIncomingReadId: Int32
        public var serverMarkedUnread: Bool
        /// The server's unread mark is read here as well.
        public var readsServerMark: Bool
        /// Messages the server counts as unread that are read here; nil when that is not known
        /// (the server read part of them on another device).
        public var readCount: Int32?
        /// Read here up to this id by «Прочитать все локально». That part survives changes to ghost
        /// mode; what ghost mode read after it does not. Nil for reads made by ghost mode only.
        public var explicitMaxIncomingReadId: Int32?
        /// Messages ghost mode read after the explicit read, which become unread again when it is
        /// turned off; nil when that is not known.
        public var readCountAfterExplicit: Int32?
        public var isExplicit: Bool {
            return self.explicitMaxIncomingReadId != nil
        }

        public init(maxIncomingReadId: Int32, serverMaxIncomingReadId: Int32, serverMarkedUnread: Bool, readsServerMark: Bool, readCount: Int32?, explicitMaxIncomingReadId: Int32? = nil, readCountAfterExplicit: Int32? = nil) {
            self.maxIncomingReadId = maxIncomingReadId
            self.serverMaxIncomingReadId = serverMaxIncomingReadId
            self.serverMarkedUnread = serverMarkedUnread
            self.readsServerMark = readsServerMark
            self.readCount = readCount
            self.explicitMaxIncomingReadId = explicitMaxIncomingReadId
            self.readCountAfterExplicit = readCountAfterExplicit
        }
    }

    private let ghostLocalReadLock = NSLock()
    private var ghostLocalReadCache: [Int64: [Int64: GhostLocalRead]] = [:]
    private var ghostLocalReadBatchDepth: [Int64: Int] = [:]
    private var ghostLocalReadsWithPendingStore = Set<Int64>()

    private func ghostLocalReadsKey(accountPeerId: Int64) -> String {
        return "donutgram.ghost.localReads.\(accountPeerId)"
    }

    // Explicit reads are stored apart, so that the rows above stay the five values every version
    // reads: [boundary, readCountAfterExplicit or -1].
    private func ghostLocalExplicitReadsKey(accountPeerId: Int64) -> String {
        return "donutgram.ghost.explicitReads.\(accountPeerId)"
    }

    // Call with ghostLocalReadLock held.
    private func ghostLocalReadsLocked(accountPeerId: Int64) -> [Int64: GhostLocalRead] {
        if let cached = self.ghostLocalReadCache[accountPeerId] {
            return cached
        }
        let explicitReads = self.defaults.dictionary(forKey: ghostLocalExplicitReadsKey(accountPeerId: accountPeerId)) ?? [:]
        var reads: [Int64: GhostLocalRead] = [:]
        for (key, value) in self.defaults.dictionary(forKey: ghostLocalReadsKey(accountPeerId: accountPeerId)) ?? [:] {
            guard let peerId = Int64(key), let values = value as? [Int], ((5 ... 7).contains(values.count)) else {
                continue
            }
            let ids = values.prefix(3).compactMap { Int32(exactly: $0) }
            guard ids.count == 3 else {
                continue
            }
            var read = GhostLocalRead(maxIncomingReadId: ids[0], serverMaxIncomingReadId: ids[1], serverMarkedUnread: values[3] != 0, readsServerMark: values[4] != 0, readCount: ids[2] >= 0 ? ids[2] : nil)
            if let explicit = (explicitReads[key] as? [Int])?.compactMap({ Int32(exactly: $0) }), explicit.count == 2 {
                // A version without explicit reads may have changed the row since: a boundary that
                // doesn't fit it is left out.
                if read.serverMaxIncomingReadId <= explicit[0] && explicit[0] <= read.maxIncomingReadId {
                    read.explicitMaxIncomingReadId = explicit[0]
                    read.readCountAfterExplicit = explicit[1] >= 0 ? explicit[1] : nil
                }
            } else if values.count == 7, values[6] > 0, let boundary = Int32(exactly: values[6]) {
                // Earlier rows kept the boundary as a seventh value, without the count after it.
                read.explicitMaxIncomingReadId = boundary
                read.readCountAfterExplicit = boundary == read.maxIncomingReadId ? 0 : nil
            } else if values.count == 6 && values[5] != 0 {
                // Or only a flag: the whole read was explicit.
                read.explicitMaxIncomingReadId = read.maxIncomingReadId
                read.readCountAfterExplicit = 0
            }
            reads[peerId] = read
        }
        self.ghostLocalReadCache[accountPeerId] = reads
        return reads
    }

    // Call with ghostLocalReadLock held.
    private func storeGhostLocalReadsLocked(accountPeerId: Int64) {
        var stored: [String: [Int]] = [:]
        var explicitReads: [String: [Int]] = [:]
        for (peerId, read) in self.ghostLocalReadCache[accountPeerId] ?? [:] {
            stored[String(peerId)] = [Int(read.maxIncomingReadId), Int(read.serverMaxIncomingReadId), Int(read.readCount ?? -1), read.serverMarkedUnread ? 1 : 0, read.readsServerMark ? 1 : 0]
            if let explicitMaxIncomingReadId = read.explicitMaxIncomingReadId {
                explicitReads[String(peerId)] = [Int(explicitMaxIncomingReadId), Int(read.readCountAfterExplicit ?? -1)]
            }
        }
        self.defaults.set(stored, forKey: ghostLocalReadsKey(accountPeerId: accountPeerId))
        if explicitReads.isEmpty {
            self.defaults.removeObject(forKey: ghostLocalExplicitReadsKey(accountPeerId: accountPeerId))
        } else {
            self.defaults.set(explicitReads, forKey: ghostLocalExplicitReadsKey(accountPeerId: accountPeerId))
        }
    }

    public func hasGhostLocalReads(accountPeerId: Int64) -> Bool {
        self.ghostLocalReadLock.lock()
        defer { self.ghostLocalReadLock.unlock() }
        return !self.ghostLocalReadsLocked(accountPeerId: accountPeerId).isEmpty
    }

    public func ghostLocalRead(accountPeerId: Int64, peerId: Int64) -> GhostLocalRead? {
        self.ghostLocalReadLock.lock()
        defer { self.ghostLocalReadLock.unlock() }
        return self.ghostLocalReadsLocked(accountPeerId: accountPeerId)[peerId]
    }

    public func ghostLocalReads(accountPeerId: Int64) -> [Int64: GhostLocalRead] {
        self.ghostLocalReadLock.lock()
        defer { self.ghostLocalReadLock.unlock() }
        return self.ghostLocalReadsLocked(accountPeerId: accountPeerId)
    }

    /// Records the chat's local read, or forgets it (`nil`).
    public func setGhostLocalRead(_ read: GhostLocalRead?, accountPeerId: Int64, peerId: Int64) {
        self.ghostLocalReadLock.lock()
        defer { self.ghostLocalReadLock.unlock() }
        guard self.ghostLocalReadsLocked(accountPeerId: accountPeerId)[peerId] != read else {
            return
        }
        self.ghostLocalReadCache[accountPeerId, default: [:]][peerId] = read
        if self.ghostLocalReadBatchDepth[accountPeerId] != nil {
            self.ghostLocalReadsWithPendingStore.insert(accountPeerId)
        } else {
            self.storeGhostLocalReadsLocked(accountPeerId: accountPeerId)
        }
    }

    /// Runs `body` and stores the local reads it changes once, when it returns. Every store writes all
    /// of the account's reads, and «Прочитать все локально» or turning ghost mode off changes many.
    public func batchGhostLocalReads<T>(accountPeerId: Int64, _ body: () throws -> T) rethrows -> T {
        self.ghostLocalReadLock.lock()
        self.ghostLocalReadBatchDepth[accountPeerId, default: 0] += 1
        self.ghostLocalReadLock.unlock()
        defer {
            self.ghostLocalReadLock.lock()
            let depth = (self.ghostLocalReadBatchDepth[accountPeerId] ?? 1) - 1
            if depth > 0 {
                self.ghostLocalReadBatchDepth[accountPeerId] = depth
            } else {
                self.ghostLocalReadBatchDepth.removeValue(forKey: accountPeerId)
                if self.ghostLocalReadsWithPendingStore.remove(accountPeerId) != nil {
                    self.storeGhostLocalReadsLocked(accountPeerId: accountPeerId)
                }
            }
            self.ghostLocalReadLock.unlock()
        }
        return try body()
    }

    /// «Скрывать сообщения заблокированных»: switching it changes what the hidden-message filters hide.
    public var hideBlockedMessages: Bool {
        get { bool(Key.hideBlockedMessages) }
        set {
            if self.hideBlockedMessages == newValue {
                return
            }
            setBool(newValue, Key.hideBlockedMessages)
            NotificationCenter.default.post(name: DGSimpleSettings.shadowBanDidChangeNotification, object: self)
        }
    }

    public var onlyAddedStickers: Bool { get { bool(Key.onlyAddedStickers) } set { setBool(newValue, Key.onlyAddedStickers) } }
    public var infiniteRecentStickers: Bool { get { bool(Key.infiniteRecentStickers) } set { setBool(newValue, Key.infiniteRecentStickers) } }
    public var stickerUnlock: Bool { get { bool(Key.stickerUnlock) } set { setBool(newValue, Key.stickerUnlock) } }
    public var hideEmptyReplyDrafts: Bool { get { bool(Key.hideEmptyReplyDrafts) } set { setBool(newValue, Key.hideEmptyReplyDrafts) } }
    public var animateColoredProfileAvatar: Bool {
        get { self.defaults.object(forKey: Key.animateColoredProfileAvatar) == nil || bool(Key.animateColoredProfileAvatar) }
        set { setBool(newValue, Key.animateColoredProfileAvatar) }
    }
    public var animatePlainProfileAvatar: Bool {
        get { bool(Key.animatePlainProfileAvatar) }
        set { setBool(newValue, Key.animatePlainProfileAvatar) }
    }
    public func animatesProfileAvatar(hasProfileColor: Bool) -> Bool {
        return hasProfileColor ? self.animateColoredProfileAvatar : self.animatePlainProfileAvatar
    }
    public var hidePaidReactions: Bool { get { bool(Key.hidePaidReactions) } set { setBool(newValue, Key.hidePaidReactions) } }
    public var hideTrendingStickers: Bool { get { bool(Key.hideTrendingStickers) } set { setBool(newValue, Key.hideTrendingStickers) } }
    public var hideTrendingEmoji: Bool { get { bool(Key.hideTrendingEmoji) } set { setBool(newValue, Key.hideTrendingEmoji) } }
    public var hideAIFeatures: Bool { get { bool(Key.hideAIFeatures) } set { setBool(newValue, Key.hideAIFeatures) } }
    public var hidePhoneNumberInChatTitle: Bool { get { bool(Key.hidePhoneNumberInChatTitle) } set { setBool(newValue, Key.hidePhoneNumberInChatTitle) } }
    public var disableProfileMusicAutoplay: Bool { get { bool(Key.disableProfileMusicAutoplay) } set { setBool(newValue, Key.disableProfileMusicAutoplay) } }
    /// «Перемотка GIF», on by default: the media viewer gives GIFs a scrubber, as videos have.
    public var gifScrubber: Bool {
        get { self.defaults.object(forKey: Key.gifScrubber) == nil ? true : bool(Key.gifScrubber) }
        set { setBool(newValue, Key.gifScrubber) }
    }
    public var hideBirthdayNotifications: Bool { get { bool(Key.hideBirthdayNotifications) } set { setBool(newValue, Key.hideBirthdayNotifications) } }
    public var hideViaBot: Bool { get { bool(Key.hideViaBot) } set { setBool(newValue, Key.hideViaBot) } }
    public var hideBotAutomation: Bool { get { bool(Key.hideBotAutomation) } set { setBool(newValue, Key.hideBotAutomation) } }
    public var removeLinkPreviews: Bool { get { bool(Key.removeLinkPreviews) } set { setBool(newValue, Key.removeLinkPreviews) } }
    // Opt-in: stop after the current selected media type instead of starting the next message.
    public var disableMediaAutoplay: Bool {
        get { bool(Key.disableMediaAutoplay) }
        set { setBool(newValue, Key.disableMediaAutoplay) }
    }
    /// 1: voice messages; 2: round videos. The selection survives disabling the master switch.
    public var disabledAutoplayMediaTypes: Int {
        get { defaults.object(forKey: Key.disabledAutoplayMediaTypes) == nil ? 3 : integer(Key.disabledAutoplayMediaTypes) }
        set { setInteger(newValue & 3, Key.disabledAutoplayMediaTypes) }
    }
    public func shouldStopAfterMedia(isRoundVideo: Bool) -> Bool {
        return disableMediaAutoplay && disabledAutoplayMediaTypes & (isRoundVideo ? 2 : 1) != 0
    }

    public func shouldShowBotAutomation() -> Bool {
        return !hideBotAutomation
    }

    public var hiddenReactions: Int { get { integer(Key.hiddenReactions) } set { setInteger(newValue, Key.hiddenReactions) } }
    public var musicPlaybackExceptions: MusicPlaybackExceptions {
        get { MusicPlaybackExceptions(rawValue: integer(Key.musicPlaybackExceptions) & 7) }
        set { setInteger(newValue.rawValue & 7, Key.musicPlaybackExceptions) }
    }
    public var removeMessageTails: Bool { get { bool(Key.removeMessageTails) } set { setBool(newValue, Key.removeMessageTails) } }
    public var blurMessages: Bool { get { bool(Key.blurMessages) } set { setBool(newValue, Key.blurMessages) } }
    public var hideShareButton: Bool { get { false } set { } }
    public var disableColoredReplies: Bool { get { bool(Key.disableColoredReplies) } set { setBool(newValue, Key.disableColoredReplies) } }
    public var showForwardDate: Bool { get { bool(Key.showForwardDate) } set { setBool(newValue, Key.showForwardDate) } }
    public var showMessageSeconds: Bool { get { bool(Key.showMessageSeconds) } set { setBool(newValue, Key.showMessageSeconds) } }
    public var downloadTikTok: Bool { get { bool(Key.downloadTikTok) } set { setBool(newValue, Key.downloadTikTok) } }
    public var downloadYouTubeShorts: Bool { get { bool(Key.downloadYouTubeShorts) } set { setBool(newValue, Key.downloadYouTubeShorts) } }
    public var signDownloadedMedia: Bool { get { bool(Key.signDownloadedMedia) } set { setBool(newValue, Key.signDownloadedMedia) } }
    /// Use the device microphone for voice and video recording, even with external inputs connected.
    /// Disabled by default; the switch is «Встроенный микрофон» in «Запись и воспроизведение» ▸ «Запись».
    public var forceBuiltInMicrophone: Bool {
        get { bool(Key.forceBuiltInMicrophone) }
        set { setBool(newValue, Key.forceBuiltInMicrophone) }
    }
    public var startRoundVideoWithRearCamera: Bool { get { bool(Key.startRoundVideoWithRearCamera) } set { setBool(newValue, Key.startRoundVideoWithRearCamera) } }
    public var roundVideoCamera: RoundVideoCamera {
        get {
            if self.defaults.object(forKey: Key.roundVideoCamera) == nil && startRoundVideoWithRearCamera { return .rear }
            return RoundVideoCamera(rawValue: integer(Key.roundVideoCamera)) ?? .front
        }
        set { setInteger(newValue.rawValue, Key.roundVideoCamera) }
    }
    public var rememberRoundVideoCamera: Bool { get { bool(Key.rememberRoundVideoCamera) } set { setBool(newValue, Key.rememberRoundVideoCamera) } }
    public var lastRoundVideoCamera: RoundVideoCamera {
        get {
            if self.defaults.object(forKey: Key.lastRoundVideoCamera) == nil {
                return roundVideoCamera == .rear ? .rear : .front
            }
            return RoundVideoCamera(rawValue: integer(Key.lastRoundVideoCamera)) == .rear ? .rear : .front
        }
        set { setInteger(newValue == .rear ? 1 : 0, Key.lastRoundVideoCamera) }
    }
    public var roundVideoZoomSlider: Bool { get { (self.defaults.object(forKey: Key.roundVideoZoomSlider) as? Bool) ?? true } set { setBool(newValue, Key.roundVideoZoomSlider) } }
    public var staticRoundVideoZoom: Bool { get { bool(Key.staticRoundVideoZoom) } set { setBool(newValue, Key.staticRoundVideoZoom) } }
    public var autoPause: Bool { get { bool(Key.autoPause) } set { setBool(newValue, Key.autoPause) } }
    /// Zero disables seeking; an unset value preserves Telegram's 15-second behavior.
    public var doubleTapSeekSeconds: Int {
        get {
            guard self.defaults.object(forKey: Key.doubleTapSeekSeconds) != nil else { return 15 }
            let value = integer(Key.doubleTapSeekSeconds)
            return [0, 5, 10, 15, 30].contains(value) ? value : 15
        }
        set { setInteger([0, 5, 10, 15, 30].contains(newValue) ? newValue : 15, Key.doubleTapSeekSeconds) }
    }

    public var showPollResultsBeforeVoting: Bool { get { bool(Key.showPollResultsBeforeVoting) } set { setBool(newValue, Key.showPollResultsBeforeVoting) } }
    public var hideServiceMessages: Bool { get { bool(Key.hideServiceMessages) } set { setBool(newValue, Key.hideServiceMessages) } }
    public var confirmReactionsInUnjoinedChats: Bool { get { bool(Key.confirmReactionsInUnjoinedChats) } set { setBool(newValue, Key.confirmReactionsInUnjoinedChats) } }
    public var confirmTelegramLinks: Bool { get { bool(Key.confirmTelegramLinks) } set { setBool(newValue, Key.confirmTelegramLinks) } }
    public var confirmChatPreviewEntry: Bool { get { bool(Key.confirmChatPreviewEntry) } set { setBool(newValue, Key.confirmChatPreviewEntry) } }
    public var showChannelForwardCount: Bool { get { bool(Key.showChannelForwardCount) } set { setBool(newValue, Key.showChannelForwardCount) } }
    /// Bitmask: video = 1, voice = 2, round video = 4.
    public var autoPauseMedia: Int {
        get { self.defaults.object(forKey: Key.autoPauseMedia) == nil ? 7 : integer(Key.autoPauseMedia) }
        set { setInteger(newValue & 7, Key.autoPauseMedia) }
    }
    public var editedIcon: Bool { get { bool(Key.editedIcon) } set { setBool(newValue, Key.editedIcon) } }
    public var showOnlineIndicator: Bool { get { bool(Key.showOnlineIndicator) } set { setBool(newValue, Key.showOnlineIndicator) } }
    public var hideGreetingSticker: Bool { get { bool(Key.hideGreetingSticker) } set { setBool(newValue, Key.hideGreetingSticker) } }
    public var commaAfterMention: Bool { get { bool(Key.commaAfterMention) } set { setBool(newValue, Key.commaAfterMention) } }
    public var removePings: Bool {
        get { self.preservationSettings?.removePings ?? self.defaults.bool(forKey: Key.removePings) }
        set {
            guard self.removePings != newValue else { return }
            self.defaults.set(newValue, forKey: Key.removePings)
            self.preservationSettings?.removePings = newValue
            NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
        }
    }

    public var unreadSwipe: Bool { get { bool(Key.unreadSwipe) } set { setBool(newValue, Key.unreadSwipe) } }
    public var convertPrices: Bool { get { bool(Key.convertPrices) } set { setBool(newValue, Key.convertPrices) } }
    public var scheduleDial: Bool { get { bool(Key.scheduleDial) } set { setBool(newValue, Key.scheduleDial) } }
    public var mediaPinch: Bool { get { bool(Key.mediaPinch) } set { setBool(newValue, Key.mediaPinch) } }
    public var favoriteVideos: Bool { get { bool(Key.favoriteVideos) } set { setBool(newValue, Key.favoriteVideos) } }
    public static var conversionCurrencies: Set<String> {
        if let rates = UserDefaults.standard.dictionary(forKey: "CurrencyConversion.rates"), !rates.isEmpty {
            return Set(rates.keys.filter { $0.count == 3 && $0.allSatisfy { $0.isASCII && $0.isUppercase } })
        }
        return Set(NSLocale.commonISOCurrencyCodes)
    }

    public var priceCurrency: String { get { string("donutgram.chats.priceCurrency") } set { setString(newValue, "donutgram.chats.priceCurrency") } }
    public var readerAvatars: Bool { get { bool(Key.readerAvatars) } set { setBool(newValue, Key.readerAvatars) } }
    public var mentionAvatars: Bool { get { bool(Key.mentionAvatars) } set { setBool(newValue, Key.mentionAvatars) } }
    public var bypassContentRestrictions: Bool { get { bool(Key.bypassContentRestrictions) } set { setBool(newValue, Key.bypassContentRestrictions) } }

    /// How many sets of stickers sent with «Анонимная отправка стикеров» an account keeps; older stickers lose theirs.
    public static let anonymousStickerPackLimit = 1000

    private let anonymousStickerPacksLock = NSLock()

    private func anonymousStickerPacksKey(accountId: Int64) -> String {
        return "donutgram.chats.anonymousStickerPacks.\(accountId)"
    }

    /// Keeps the set of a sticker an account sent with «Анонимная отправка стикеров», by the id of the file the server
    /// made (`MediaId.id`): the same file in a published scheduled message, a quick reply or a forward finds it too.
    public func setAnonymousStickerPackData(_ data: Data, accountId: Int64, fileId: Int64) {
        let key = self.anonymousStickerPacksKey(accountId: accountId)
        let id = String(fileId)
        self.anonymousStickerPacksLock.lock()
        defer { self.anonymousStickerPacksLock.unlock() }
        let stored = self.defaults.dictionary(forKey: key)
        var order = stored?["order"] as? [String] ?? []
        var packs = stored?["packs"] as? [String: Data] ?? [:]
        order.removeAll(where: { $0 == id })
        order.append(id)
        packs[id] = data
        let excess = order.count - DGSimpleSettings.anonymousStickerPackLimit
        if excess > 0 {
            for removedId in order.prefix(excess) {
                packs[removedId] = nil
            }
            order.removeFirst(excess)
        }
        let value: [String: Any] = ["order": order, "packs": packs]
        self.defaults.set(value, forKey: key)
    }

    public func anonymousStickerPackData(accountId: Int64, fileId: Int64) -> Data? {
        self.anonymousStickerPacksLock.lock()
        defer { self.anonymousStickerPacksLock.unlock() }
        let packs = self.defaults.dictionary(forKey: self.anonymousStickerPacksKey(accountId: accountId))?["packs"] as? [String: Data]
        return packs?[String(fileId)]
    }

    public var anonymousStickerSending: Bool { get { bool(Key.anonymousStickerSending) } set { setBool(newValue, Key.anonymousStickerSending) } }
    public var gifUnlock: Bool { get { bool(Key.gifUnlock) } set { setBool(newValue, Key.gifUnlock) } }
    /// Shared with the notification extension (`DGMessagePreservationSettings`).
    public var keepBannedChats: Bool {
        get { self.preservationSettings?.keepBannedChats ?? self.defaults.bool(forKey: Key.keepBannedChats) }
        set {
            guard self.keepBannedChats != newValue else { return }
            self.defaults.set(newValue, forKey: Key.keepBannedChats)
            self.preservationSettings?.keepBannedChats = newValue
            NotificationCenter.default.post(name: DGSimpleSettings.didChangeNotification, object: self)
        }
    }
    public var hideArchive: Bool { get { bool(Key.hideArchive) } set { setBool(newValue, Key.hideArchive) } }
    public var hideGiftButton: Bool { get { bool(Key.hideGiftButton) } set { setBool(newValue, Key.hideGiftButton) } }
    /// «В начало чата» in the menu of a chat's avatar (long press). On until switched off.
    public var jumpToStartInChatMenu: Bool {
        get { self.defaults.object(forKey: Key.jumpToStartInChatMenu) == nil ? true : bool(Key.jumpToStartInChatMenu) }
        set { setBool(newValue, Key.jumpToStartInChatMenu) }
    }
    /// 0: standard, 1: fast, 2: ultra. Values outside this range fall back to standard.
    public var downloadAcceleration: Int { get { min(max(integer(Key.downloadAcceleration), 0), 2) } set { setInteger(min(max(newValue, 0), 2), Key.downloadAcceleration) } }
    public var accelerateUpload: Bool { get { bool(Key.accelerateUpload) } set { setBool(newValue, Key.accelerateUpload) } }
    public var showMediaTransferSpeed: Bool {
        get { self.defaults.object(forKey: Key.showMediaTransferSpeed) == nil ? true : bool(Key.showMediaTransferSpeed) }
        set { setBool(newValue, Key.showMediaTransferSpeed) }
    }
    public var showVideoProcessingProgress: Bool {
        get { self.defaults.object(forKey: Key.showVideoProcessingProgress) == nil ? true : bool(Key.showVideoProcessingProgress) }
        set { setBool(newValue, Key.showVideoProcessingProgress) }
    }

    public func shouldShowMediaTransferDetails(isProcessing: Bool) -> Bool {
        return isProcessing ? self.showVideoProcessingProgress : self.showMediaTransferSpeed
    }
    public var transcriptionBackend: TranscriptionBackend {
        get { TranscriptionBackend(rawValue: string(Key.transcriptionBackend)) ?? .auto }
        set { setString(newValue.rawValue, Key.transcriptionBackend) }
    }

    /// Whether to transcribe a message on device. `telegramCanTranscribe` is true when Telegram itself
    /// can transcribe the message right now: Premium, a group boost or a free trial attempt.
    public func usesAppleTranscription(telegramCanTranscribe: Bool) -> Bool {
        switch self.transcriptionBackend {
        case .telegram:
            return false
        case .apple:
            return true
        case .auto:
            return !telegramCanTranscribe
        }
    }
}

/// Every message-preview setting is part of the list row's diff key.
public struct DGMessagePreviewConfiguration: Equatable {
    public let removeTails: Bool
    public let showSeconds: Bool
    public let disableReplyColors: Bool
    public let editedIcon: Bool
    public let hidePremiumEmoji: Bool
    public let mentionComma: Bool
    public let mentionAvatars: Bool
    public let forwardDate: Bool
}

extension DGSimpleSettings {
    private static let hiddenNameCharacters: CharacterSet = {
        var result = CharacterSet.controlCharacters
        for range in [0x034f...0x034f, 0x115f...0x1160, 0x17b4...0x17b5, 0x2028...0x2029, 0x2800...0x2800, 0x3164...0x3164, 0xfe00...0xfe0e, 0xffa0...0xffa0] {
            for value in range {
                if let scalar = Unicode.Scalar(value) {
                    result.insert(scalar)
                }
            }
        }
        result.remove(charactersIn: "\u{200c}\u{200d}")
        return result
    }()

    private func cleanName(_ name: String) -> String {
        var result = String.UnicodeScalarView()
        var visible = false
        for scalar in name.unicodeScalars {
            if Self.hiddenNameCharacters.contains(scalar) || (scalar.properties.generalCategory == .unassigned && scalar.properties.isDefaultIgnorableCodePoint) {
                continue
            }
            result.append(scalar)
            if !scalar.properties.isWhitespace && !scalar.properties.isDefaultIgnorableCodePoint {
                visible = true
            }
        }
        guard visible else { return "" }
        return result.count == name.unicodeScalars.count ? name : String(result).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func displayNameParts(first: String, last: String, phone: String?, username: @autoclosure () -> String?) -> (first: String, last: String) {
        guard replaceInvisibleNames, !first.isEmpty || !last.isEmpty else { return (first, last) }
        let given = cleanName(first)
        let family = cleanName(last)
        if !given.isEmpty || !family.isEmpty {
            return (given, family)
        }
        if let phone, !phone.isEmpty, !hidePhoneNumber, !hidePhoneNumberInChatTitle {
            return (phone.hasPrefix("+") ? phone : "+" + phone, "")
        }
        if let handle = username(), !handle.isEmpty {
            return ("@" + handle, "")
        }
        return ("invisible name", "")
    }
}
