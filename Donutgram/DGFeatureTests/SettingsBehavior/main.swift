import Foundation

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}

let mode = CommandLine.arguments[1]
let suiteName = CommandLine.arguments[2]
let defaults = UserDefaults(suiteName: suiteName)!
let settings = DGSimpleSettings(defaults: defaults)

if mode == "write" {
    defaults.removePersistentDomain(forName: suiteName)
    let hidden = "\u{2800}\u{3164}\u{ad}\u{200b}"
    func name(_ first: String, _ last: String = "", phone: String? = nil, username: String? = nil) -> (first: String, last: String) {
        return settings.displayNameParts(first: first, last: last, phone: phone, username: username)
    }
    check(settings.replaceInvisibleNames, "invisible names are replaced by default")
    check(name("", phone: "123").first.isEmpty, "empty account names keep the native fallback")
    check(name(hidden, "Smith", phone: "123") == ("", "Smith"), "visible surname wins")
    check(name("A" + hidden + "B").first == "AB", "invisible characters are stripped")
    check(name("\u{1f469}\u{200d}\u{1f4bb}").first.unicodeScalars.count == 3, "emoji joiners survive")
    check(name(hidden, phone: "123", username: "test").first == "+123", "phone wins over username")
    settings.hidePhoneNumber = true
    check(name(hidden, phone: "123", username: "test").first == "@test", "hidden phones stay private")
    settings.hidePhoneNumber = false
    settings.hidePhoneNumberInChatTitle = true
    check(name(hidden, phone: "+123").first == "invisible name", "chat title privacy is respected")
    settings.hidePhoneNumberInChatTitle = false
    settings.replaceInvisibleNames = false
    check(name(hidden).first == hidden, "disabled replacement preserves raw characters")
    check(!settings.mediaPinch && !settings.favoriteVideos && !settings.scheduleDial && !settings.convertPrices && !settings.unreadSwipe, "new chat controls default to off")
    check(settings.priceCurrency.isEmpty, "currency follows the device by default")
    settings.mediaPinch = true
    settings.favoriteVideos = true
    settings.scheduleDial = true
    settings.convertPrices = true
    settings.unreadSwipe = true
    settings.priceCurrency = "RUB"
    check(settings.channelJoinAction == .addToNews, "channels are added to news by default")
    check(settings.channelBottomButton == .mute, "joined channels show the mute button by default")
    settings.channelBottomButton = .discuss
    settings.channelJoinAction = .subscribe
    check(settings.showMediaTransferSpeed && settings.showVideoProcessingProgress, "media transfer indicators start enabled")
    settings.showMediaTransferSpeed = false
    check(!settings.shouldShowMediaTransferDetails(isProcessing: false) && settings.shouldShowMediaTransferDetails(isProcessing: true), "hiding transfer speed keeps video processing progress")
    settings.showVideoProcessingProgress = false
    check(!settings.shouldShowMediaTransferDetails(isProcessing: false) && !settings.shouldShowMediaTransferDetails(isProcessing: true), "both indicators can be disabled")
    settings.showMediaTransferSpeed = true
    check(settings.shouldShowMediaTransferDetails(isProcessing: false) && !settings.shouldShowMediaTransferDetails(isProcessing: true), "speed can be shown without video processing progress")
    settings.showMediaTransferSpeed = false
    var transferRate = DGMediaTransferRate()
    check(transferRate.update(key: "small-photo", bytes: 0, timestamp: 0.0) == nil, "speed needs two real progress samples")
    check(transferRate.update(key: "small-photo", bytes: 128, timestamp: 0.25) == 512, "small photos have no speed threshold")
    check(transferRate.update(key: "small-photo", bytes: 128, timestamp: 2.25) == 0, "a stalled transfer stops showing its previous speed")
    check(transferRate.update(key: "other-file", bytes: 64, timestamp: 3.0) == nil, "a reused message node resets its rate")
    check(DGMediaTransferRate.transferredBytes(total: Int64.max, progress: 1.0) == Int64.max, "completed progress cannot overflow")
    check(settings.visualWalletBalance(accountId: 1001) == nil, "visual wallet balance starts disabled")
    settings.setVisualWalletBalanceText("123,456789012", accountId: 1001)
    settings.setVisualWalletBalanceText("0", accountId: 1002)
    check(settings.visualWalletBalance(accountId: 1001) == 123_456_789_012, "visual wallet balance preserves exact nanograms")
    check(settings.visualWalletBalance(accountId: 1002) == 0, "another account can have its own zero balance")
    check(settings.avatarShape == 0, "avatars must start with the original shape")
    check(settings.avatarShape(for: .forums) == 2, "forums start with a rounded square")
    check(!settings.showAvatarInShapePicker, "photo previews are opt-in")
    check(!settings.avatarShapesEnabled, "new installs use native avatars")
    settings.avatarShape = 13
    let migrated = DGSimpleSettings(defaults: defaults)
    check(migrated.avatarShapesEnabled, "existing custom shapes stay enabled on upgrade")
    settings.showAvatarInShapePicker = true
    for category in DGSimpleSettings.AvatarCategory.allCases {
        check(settings.avatarShape(for: category) == 13, "existing shape carries over to every category")
    }
    settings.setAvatarShape(0, for: .forums)
    settings.setAvatarShape(23, for: .bots)
    settings.setAvatarShape(15, for: .channels)
    settings.setAvatarShape(4, for: .groups)
    check(settings.avatarShape(for: .people) == 13, "other choices leave people untouched")
    check(!settings.disableMediaAutoplay && settings.disabledAutoplayMediaTypes == 3, "existing sequential playback must remain enabled by default")
    check(!settings.hidePaidReactions && !settings.hideViaBot && !settings.hideBirthdayNotifications, "hiding must be opt-in")
    check(!settings.hideServiceMessages && !settings.confirmReactionsInUnjoinedChats && !settings.confirmTelegramLinks && !settings.confirmChatPreviewEntry, "safety switches must be opt-in")
    check(!settings.disableStoryCameraSwipe, "the swipe to the story camera must stay on by default")
    check(!settings.disableGiftStarsRedirect, "gift sales open Stars by default")
    check(!settings.keepBannedChats, "keeping banned chats is opt-in")
    check(settings.visualLabel(accountId: 1001) == .none, "visual badge is disabled by default")
    check(settings.visualLabel(accountId: 1002) == .none, "another account starts without a badge")
    settings.setVisualLabel(.scam, accountId: 1001)
    check(settings.visualLabel(accountId: 1001) == .scam, "badge applies to selected account")
    check(settings.visualLabel(accountId: 1002) == .none, "badge never leaks between accounts")
    settings.setVisualLabel(.bot, accountId: 1002)
    check(settings.jumpToStartInChatMenu, "«В начало чата» is in the avatar menu by default")
    for enabled in [false, true] {
        settings.disableMediaAutoplay = enabled
        for mask in 0 ... 3 {
            settings.disabledAutoplayMediaTypes = mask
            check(settings.shouldStopAfterMedia(isRoundVideo: false) == (enabled && mask & 1 != 0), "stop after a completed voice message")
            check(settings.shouldStopAfterMedia(isRoundVideo: true) == (enabled && mask & 2 != 0), "stop after a completed round video")
        }
    }
    for hidden in [false, true] {
        settings.hideBotAutomation = hidden
        check(settings.shouldShowBotAutomation() == !hidden, "the bot automation panel follows its own switch")
    }
    settings.hidePaidReactions = true
    check(!settings.hideEmptyReplyDrafts, "hiding empty reply drafts is opt-in")
    check(!settings.neutralComposeButton, "the compose button keeps its accent color by default")
    settings.neutralComposeButton = true
    check(settings.animatesProfileAvatar(hasProfileColor: true), "colored profiles animate by default")
    check(!settings.animatesProfileAvatar(hasProfileColor: false), "plain profiles can opt into the animation")
    settings.animateColoredProfileAvatar = false
    settings.animatePlainProfileAvatar = true
    check(!settings.animatesProfileAvatar(hasProfileColor: true) && settings.animatesProfileAvatar(hasProfileColor: false), "profile colors use independent animation settings")
    check(settings.ghostConfirmOnlineActions && !settings.shouldConfirmGhostOnlineAction, "the default online warning only applies in Ghost Mode")
    settings.ghostModeEnabled = true
    check(settings.shouldConfirmGhostOnlineAction, "Ghost Mode asks before exposing hidden presence")
    settings.ghostSendOnline = true
    settings.ghostAutomaticOffline = false
    check(!settings.shouldConfirmGhostOnlineAction, "explicitly visible presence does not need a warning")
    settings.ghostAutomaticOffline = true
    check(settings.shouldConfirmGhostOnlineAction, "automatic offline can still require a warning in Ghost Mode")
    settings.ghostModeEnabled = false
    settings.ghostAutomaticOffline = true
    check(settings.ghostConfirmOnlineActions && !settings.shouldConfirmGhostOnlineAction, "Ghost Mode must be on even with automatic offline and warnings enabled")
    settings.ghostAutomaticOffline = false
    settings.ghostConfirmOnlineActions = false
    settings.hideEmptyReplyDrafts = true
    check(!settings.stickerUnlock && !settings.hideTrendingStickers && !settings.hideTrendingEmoji && !settings.hideAIFeatures && !settings.hidePhoneNumberInChatTitle && !settings.disableProfileMusicAutoplay, "new media preferences preserve the default behavior")
    check(settings.gifScrubber, "GIFs get a scrubber until it is switched off")
    settings.gifScrubber = false
    settings.stickerUnlock = true
    settings.hideTrendingStickers = true
    settings.hideTrendingEmoji = true
    settings.hideAIFeatures = true
    settings.hidePhoneNumberInChatTitle = true
    settings.disableProfileMusicAutoplay = true
    settings.hideBirthdayNotifications = true
    settings.disableStoryCameraSwipe = true
    settings.disableGiftStarsRedirect = true
    settings.keepBannedChats = true
    settings.hideViaBot = true
    settings.hideBotAutomation = true
    settings.removeLinkPreviews = true
    settings.hideServiceMessages = true
    settings.confirmReactionsInUnjoinedChats = true
    settings.confirmTelegramLinks = true
    settings.confirmChatPreviewEntry = true
    settings.disabledAutoplayMediaTypes = 1
    settings.disableMediaAutoplay = false
    check(settings.disabledAutoplayMediaTypes == 1, "turning the stop switch off must preserve its selection")
    check(!settings.shouldStopAfterMedia(isRoundVideo: false) && !settings.shouldStopAfterMedia(isRoundVideo: true), "switch off restores Telegram autoplay for both types")
    settings.disableMediaAutoplay = true
    settings.jumpToStartInChatMenu = false
    let packData = Data([1, 2, 3])
    settings.setAnonymousStickerPackData(packData, accountId: 1001, fileId: 5001)
    check(settings.anonymousStickerPackData(accountId: 1001, fileId: 5001) == packData, "sticker pack data is saved")
    check(settings.anonymousStickerPackData(accountId: 1002, fileId: 5001) == nil, "sticker packs are isolated by account")
    check(settings.anonymousStickerPackData(accountId: 1001, fileId: 5002) == nil, "sticker packs are isolated by file")
    let packLimit = Int64(DGSimpleSettings.anonymousStickerPackLimit)
    for fileId in 1 ... packLimit {
        settings.setAnonymousStickerPackData(Data([4]), accountId: 1003, fileId: fileId)
    }
    settings.setAnonymousStickerPackData(Data([5]), accountId: 1003, fileId: 1)
    settings.setAnonymousStickerPackData(Data([6]), accountId: 1003, fileId: packLimit + 1)
    check(settings.anonymousStickerPackData(accountId: 1003, fileId: 2) == nil, "past the limit the oldest sticker pack is dropped")
    check(settings.anonymousStickerPackData(accountId: 1003, fileId: 1) == Data([5]), "saving a sticker pack again makes it the newest")
    check(settings.anonymousStickerPackData(accountId: 1003, fileId: 3) == Data([4]) && settings.anonymousStickerPackData(accountId: 1003, fileId: packLimit + 1) == Data([6]), "the newer sticker packs stay")
    check(!settings.hideBlockedMessages && settings.hiddenBlockedPeerIds.isEmpty && !settings.hasShadowBans, "hiding blocked peers is opt-in")
    settings.setBlockedPeerIds([7001, 7002], accountId: 1001)
    settings.setPeerBlocked(true, peerId: 7101, accountId: 1002)
    check(settings.blockedPeerIds(accountId: 1001) == [7001, 7002] && settings.blockedPeerIds(accountId: 1002) == [7101], "blocked peers are kept per account")
    check(settings.hiddenBlockedPeerIds.isEmpty, "nothing is hidden while the switch is off")
    settings.hideBlockedMessages = true
    check(settings.hiddenBlockedPeerIds.isEmpty, "nothing is hidden before the shown account is known")
    settings.setBlockedPeersShownAccountId(1001)
    check(settings.hiddenBlockedPeerIds == [7001, 7002] && settings.hasShadowBans, "the shown account's blocked peers are hidden")
    settings.setPeerBlocked(false, peerId: 7002, accountId: 1001)
    settings.setPeerBlocked(true, peerId: 7003, accountId: 1001)
    check(settings.hiddenBlockedPeerIds == [7001, 7003], "a block and an unblock apply at once")
    settings.setBlockedPeersShownAccountId(1002)
    check(settings.hiddenBlockedPeerIds == [7101], "another shown account hides its own blocked peers")
    defaults.synchronize()
    print("settings behavior checks passed")
} else if mode == "read" {
    check(settings.mediaPinch && settings.favoriteVideos && settings.scheduleDial && settings.convertPrices && settings.unreadSwipe, "chat controls survive relaunch")
    check(settings.priceCurrency == "RUB", "chosen currency survives relaunch")
    settings.favoriteVideos = false
    check(settings.mediaPinch && !settings.favoriteVideos, "the two media panel settings are independent")
    check(settings.avatarShape == 13, "the avatar shape must persist across launches")
    check(settings.avatarShape(for: .people) == 13 && settings.avatarShape(for: .bots) == 23, "people and bots have separate shapes")
    check(settings.avatarShape(for: .groups) == 4 && settings.avatarShape(for: .channels) == 15, "groups and channels have separate shapes")
    check(settings.avatarShape(for: .forums) == 0, "an explicit circle survives relaunch")
    check(settings.channelJoinAction == .subscribe, "the channel join action survives process restart")
    check(settings.channelBottomButton == .discuss, "the joined-channel action survives changing the join action and restarting")
    check(!settings.showMediaTransferSpeed && !settings.showVideoProcessingProgress, "disabled transfer indicators survive process restart")
    settings.showVideoProcessingProgress = true
    check(!settings.shouldShowMediaTransferDetails(isProcessing: false) && settings.shouldShowMediaTransferDetails(isProcessing: true), "processing progress can be enabled independently after restart")
    check(settings.visualWalletBalance(accountId: 1001) == 123_456_789_012, "visual wallet balance survives process restart")
    check(settings.visualWalletBalance(accountId: 1002) == 0, "zero visual balance survives independently")
    settings.setVisualWalletBalanceText("", accountId: 1001)
    check(settings.visualWalletBalance(accountId: 1001) == nil, "clearing visual wallet balance restores normal display")
    check(settings.hideEmptyReplyDrafts, "hiding empty reply drafts survives a process restart")
    check(settings.neutralComposeButton, "the compose button color survives a process restart")
    check(!settings.animateColoredProfileAvatar && settings.animatePlainProfileAvatar, "profile avatar animation settings survive a process restart independently")
    settings.ghostModeEnabled = true
    check(!settings.ghostConfirmOnlineActions && !settings.shouldConfirmGhostOnlineAction, "turning Ghost Mode back on preserves the user's warning preference")
    settings.ghostModeEnabled = false
    check(!settings.replaceInvisibleNames, "name preference survives a restart")
    check(settings.stickerUnlock && settings.hideTrendingStickers && settings.hideTrendingEmoji && settings.hideAIFeatures && settings.hidePhoneNumberInChatTitle && settings.disableProfileMusicAutoplay, "media preferences survive a process restart")
    check(!settings.gifScrubber, "a switched-off GIF scrubber stays off after a process restart")
    check(settings.anonymousStickerPackData(accountId: 1001, fileId: 5001) == Data([1, 2, 3]), "sticker pack data survives process restart")
    check(settings.anonymousStickerPackData(accountId: 1003, fileId: Int64(DGSimpleSettings.anonymousStickerPackLimit) + 1) == Data([6]), "the newest sticker packs survive process restart")
    check(settings.hideBlockedMessages, "hiding blocked peers must survive process restart")
    check(settings.blockedPeerIds(accountId: 1001) == [7001, 7003] && settings.blockedPeerIds(accountId: 1002) == [7101], "blocked peers must survive process restart")
    check(settings.hiddenBlockedPeerIds.isEmpty, "each launch sets the shown account again")
    check(settings.hidePaidReactions && settings.hideBirthdayNotifications && settings.hideViaBot, "visibility preferences must survive process restart")
    check(settings.hideBotAutomation && settings.removeLinkPreviews, "bot/link preferences must survive process restart")
    check(settings.hideServiceMessages && settings.confirmReactionsInUnjoinedChats && settings.confirmTelegramLinks && settings.confirmChatPreviewEntry, "safety preferences must survive process restart")
    check(settings.disableStoryCameraSwipe, "turning off the swipe to the story camera must survive process restart")
    check(settings.disableGiftStarsRedirect, "disabling the gift Stars redirect must survive process restart")
    check(settings.keepBannedChats, "keeping banned chats must survive process restart")
    check(settings.visualLabel(accountId: 1001) == .scam, "account badge must persist across restart")
    check(settings.visualLabel(accountId: 1002) == .bot, "second account badge must persist independently")
    settings.setVisualLabel(.none, accountId: 1001)
    check(settings.visualLabel(accountId: 1001) == .none, "visual badge can be disabled")
    check(settings.visualLabel(accountId: 1002) == .bot, "disabling badge does not affect other account")
    settings.disableGiftStarsRedirect = false
    check(!settings.disableGiftStarsRedirect, "the gift Stars redirect can be enabled again")
    check(!settings.jumpToStartInChatMenu, "a hidden «В начало чата» stays hidden after a restart")
    settings.jumpToStartInChatMenu = true
    check(settings.jumpToStartInChatMenu, "«В начало чата» can be shown again")
    check(settings.disableMediaAutoplay && settings.disabledAutoplayMediaTypes == 1, "autoplay preferences must survive process restart")
    check(settings.shouldStopAfterMedia(isRoundVideo: false) && !settings.shouldStopAfterMedia(isRoundVideo: true), "persisted selection stops after voice but allows continuation after round videos")
    settings.disableMediaAutoplay = false
    check(!settings.shouldStopAfterMedia(isRoundVideo: false) && !settings.shouldStopAfterMedia(isRoundVideo: true), "switch off restores normal autoplay after a restart")
    settings.disableMediaAutoplay = true
    check(settings.shouldStopAfterMedia(isRoundVideo: false) && !settings.shouldStopAfterMedia(isRoundVideo: true), "re-enabling the stop switch restores its selection")
    check(settings.showAvatarInShapePicker, "preview choice survives restart")
    check(settings.avatarShapesEnabled, "master switch persists")
    settings.avatarShapesEnabled = false
    let disabled = DGSimpleSettings(defaults: defaults)
    check(!disabled.avatarShapesEnabled && disabled.avatarShape(for: .bots) == 23 && disabled.showAvatarInShapePicker, "switching off preserves choices across launches")
    disabled.avatarShapesEnabled = true
    check(settings.avatarShapesEnabled && settings.avatarShape(for: .groups) == 4, "switching on restores category choices")
    settings.avatarGlow = true
    settings.setAvatarShape(9, for: .people)
    settings.resetAvatarShapes()
    check(!settings.avatarShapesEnabled, "reset turns off custom shapes")
    check(!settings.showAvatarInShapePicker && settings.avatarShape == 0, "reset clears preview and legacy shape")
    for category in DGSimpleSettings.AvatarCategory.allCases {
        check(settings.avatarShape(for: category) == (category == .forums ? 2 : 0), "reset restores each default")
    }
    check(settings.avatarGlow, "shape reset leaves unrelated preferences alone")
    defaults.removePersistentDomain(forName: suiteName)
    print("settings process-restart checks passed")
} else {
    fatalError("unknown check mode")
}
