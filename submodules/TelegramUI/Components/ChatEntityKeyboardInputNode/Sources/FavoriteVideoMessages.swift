import TelegramPresentationData

public enum FavoriteVideoMessageText {
    public static func localized(_ strings: PresentationStrings, _ russian: String, _ english: String) -> String {
        return strings.primaryComponent.languageCode.hasPrefix("ru") ? russian : english
    }
}
