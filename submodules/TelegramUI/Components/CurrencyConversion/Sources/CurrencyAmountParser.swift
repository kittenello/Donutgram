import Foundation

public struct MessageCurrencyAmount: Equatable {
    public let value: Double
    public let currency: String
    public let source: String
    public let range: NSRange
}

public enum CurrencyAmountParser {
    private static let exactWords: [String: String] = [
        "usdt": "USDT", "юсдт": "USDT", "usdc": "USDC", "btc": "BTC", "eth": "ETH",
        "ton": "GRAM", "gram": "GRAM", "toncoin": "GRAM", "sol": "SOL",
        "$": "USD", "usd": "USD", "buck": "USD", "bucks": "USD",
        "€": "EUR", "eur": "EUR", "euro": "EUR", "euros": "EUR", "евро": "EUR", "євро": "EUR",
        "£": "GBP", "gbp": "GBP",
        "¥": "JPY", "￥": "JPY", "円": "JPY", "jpy": "JPY", "yen": "JPY",
        "元": "CNY", "cny": "CNY", "rmb": "CNY",
        "₽": "RUB", "rub": "RUB", "руб": "RUB", "руб.": "RUB", "р": "RUB", "р.": "RUB",
        "₴": "UAH", "uah": "UAH", "грн": "UAH", "грн.": "UAH",
        "byn": "BYN",
        "₸": "KZT", "kzt": "KZT", "tenge": "KZT", "тенге": "KZT", "тг": "KZT",
        "₹": "INR", "inr": "INR",
        "₩": "KRW", "krw": "KRW", "won": "KRW",
        "฿": "THB", "thb": "THB", "baht": "THB", "бат": "THB",
        "₫": "VND", "vnd": "VND", "dong": "VND", "dongs": "VND",
        "₱": "PHP", "php": "PHP",
        "zł": "PLN", "pln": "PLN",
        "kč": "CZK", "czk": "CZK",
        "chf": "CHF", "franc": "CHF", "francs": "CHF", "франк": "CHF", "франка": "CHF", "франков": "CHF",
        "₺": "TRY", "try": "TRY", "лир": "TRY", "лира": "TRY", "лиры": "TRY",
        "₾": "GEL", "gel": "GEL", "lari": "GEL", "лари": "GEL",
        "֏": "AMD", "amd": "AMD", "драм": "AMD",
        "uzs": "UZS", "сум": "UZS",
        "aed": "AED",
        "₪": "ILS", "ils": "ILS"
    ]

    private static let stems: [(String, String)] = [
        ("dollar", "USD"), ("доллар", "USD"), ("долл.", "USD"), ("долар", "USD"), ("бакс", "USD"),
        ("иен", "JPY"), ("йен", "JPY"),
        ("злот", "PLN"), ("манат", "AZN"), ("форинт", "HUF"), ("фунт", "GBP"),
        ("yuan", "CNY"), ("юан", "CNY"),
        ("ruble", "RUB"), ("rouble", "RUB"), ("рубл", "RUB"),
        ("hryvni", "UAH"), ("гривн", "UAH"), ("гривен", "UAH"), ("гривень", "UAH"),
        ("rupee", "INR"), ("рупи", "INR"),
        ("донг", "VND"),
        ("zlot", "PLN"),
        ("korun", "CZK"),
        ("liras", "TRY"), ("lira", "TRY"),
        ("dirham", "AED"), ("дирхам", "AED"),
        ("shekel", "ILS"), ("шекел", "ILS")
    ]

    private static let capitalOnlyCodes: Set<String> = ["gel", "try", "amd", "php", "ton", "gram", "sol"]

    private static let additionalCodes: Set<String> = ["BTC", "ETH", "SOL", "TON", "RMB"]

    private static func currency(for rawToken: String, supported: Set<String>) -> String? {
        let token = rawToken.lowercased()
        if token.isEmpty {
            return nil
        }
        let bare = token.hasSuffix(".") && token.count > 1 ? String(token.dropLast()) : token
        if let code = exactWords[token] ?? exactWords[bare] {
            if capitalOnlyCodes.contains(bare) && rawToken != rawToken.uppercased() {
                return nil
            }
            return code
        }
        if bare.count == 3, rawToken == rawToken.uppercased(), supported.contains(bare.uppercased()) {
            return bare.uppercased()
        }
        for (stem, code) in stems {
            if token.hasPrefix(stem) {
                return code
            }
        }
        return nil
    }

    private static let numberPattern = "(?<![\\d.,])(\\d{1,3}(?:[ \\u00a0\\u202f.,]\\d{3})+(?![\\d])|\\d+)(?:[.,](\\d{1,2})(?![\\d]))?\\s?(?:((?i:k|к|тыс(?:яч[аи]?)?\\.?|млн\\.?|миллион(?:а|ов)?|млрд\\.?|миллиард(?:а|ов)?|mln|m|bn|b))(?![A-Za-zА-Яа-яЁёІіЇїЄєłčŁČ]))?"
    private static let signs = "[$€£¥￥円元₽₴₸₹₩฿₫₱₺₾֏₪]"
    private static let cryptoRegex = try? NSRegularExpression(pattern: #"(?<![\p{L}\d.,])(?:(USDT|USDC|BTC|ETH|SOL|TON|GRAM)\s?(\d+[.,]\d{3,9})|(\d+[.,]\d{3,9})\s?(USDT|USDC|BTC|ETH|SOL|TON|GRAM))(?![\p{L}\d])"#)
    private static let afterRegex = try? NSRegularExpression(pattern: numberPattern + "\\s?(" + signs + "|[A-Za-zА-Яа-яЁёІіЇїЄєłč]{1,10}\\.?)(?![A-Za-zА-Яа-яЁёІіЇїЄє])", options: [.caseInsensitive])
    private static let beforeRegex = try? NSRegularExpression(pattern: "(?<![A-Za-zА-Яа-яЁё])(" + signs + "|USDT|USDC|GRAM|[A-Z]{3})\\s?" + numberPattern + "(?![A-Za-zА-Яа-яЁёІіЇїЄє\\d])", options: [])

    private static func parseNumber(_ integer: String, _ fraction: String?, _ multiplier: String?) -> Double? {
        let digits = integer.filter { $0.isNumber }
        guard var value = Double(digits) else {
            return nil
        }
        if let fraction, !fraction.isEmpty, let fractionValue = Double("0." + fraction) {
            value += fractionValue
        }
        if let multiplier = multiplier?.lowercased() {
            if multiplier.hasPrefix("млрд") || multiplier.hasPrefix("миллиард") || multiplier == "bn" || multiplier == "b" {
                value *= 1000000000.0
            } else if multiplier.hasPrefix("млн") || multiplier.hasPrefix("миллион") || multiplier == "m" || multiplier == "mln" {
                value *= 1000000.0
            } else if multiplier.hasPrefix("к") || multiplier.hasPrefix("k") || multiplier.hasPrefix("тыс") {
                value *= 1000.0
            }
        }
        return value.isFinite && value > 0.0 ? value : nil
    }

    public static func amounts(in text: String, limit: Int = 30, distinct: Bool = true) -> [MessageCurrencyAmount] {
        guard text.rangeOfCharacter(from: .decimalDigits) != nil else { return [] }
        let supported = CurrencyConversion.shared.supportedCodes
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        var result: [MessageCurrencyAmount] = []
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let groupRange = match.range(at: index)
            return groupRange.location == NSNotFound ? nil : nsText.substring(with: groupRange)
        }
        func add(_ value: Double, _ code: String, _ matchRange: NSRange) {
            var trimmed = matchRange
            while trimmed.length > 0, let scalar = UnicodeScalar(nsText.character(at: trimmed.location)), CharacterSet.whitespaces.contains(scalar) {
                trimmed.location += 1
                trimmed.length -= 1
            }
            while trimmed.length > 0, let scalar = UnicodeScalar(nsText.character(at: trimmed.location + trimmed.length - 1)), CharacterSet.whitespaces.contains(scalar) {
                trimmed.length -= 1
            }
            if result.contains(where: { NSIntersectionRange($0.range, trimmed).length > 0 }) {
                return
            }
            result.append(MessageCurrencyAmount(value: value, currency: code, source: nsText.substring(with: trimmed), range: trimmed))
        }
        cryptoRegex?.enumerateMatches(in: text, options: [], range: range) { match, _, _ in
            guard let match, let raw = group(match, 1) ?? group(match, 4), let code = currency(for: raw, supported: supported),
                  let number = group(match, 2) ?? group(match, 3),
                  let value = Double(number.replacingOccurrences(of: ",", with: ".")), value > 0 else { return }
            add(value, code, match.range)
        }
        afterRegex?.enumerateMatches(in: text, options: [], range: range, using: { match, _, _ in
            guard let match, let integer = group(match, 1), let token = group(match, 4), let code = currency(for: token, supported: supported), let value = parseNumber(integer, group(match, 2), group(match, 3)) else {
                return
            }
            add(value, code, match.range)
        })
        beforeRegex?.enumerateMatches(in: text, options: [], range: range, using: { match, _, _ in
            guard let match, let token = group(match, 1), let integer = group(match, 2), let value = parseNumber(integer, group(match, 3), group(match, 4)) else {
                return
            }
            let code: String?
            if token.count == 3 {
                code = (supported.contains(token) || additionalCodes.contains(token)) ? (token == "RMB" ? "CNY" : token == "TON" ? "GRAM" : token) : nil
            } else {
                code = currency(for: token, supported: supported)
            }
            guard let code else {
                return
            }
            add(value, code, match.range)
        })
        result.sort(by: { $0.range.location < $1.range.location })
        var unique: [MessageCurrencyAmount] = []
        for amount in result where !distinct || !unique.contains(where: { $0.value == amount.value && $0.currency == amount.currency }) {
            unique.append(amount)
            if unique.count >= limit {
                break
            }
        }
        return unique
    }
}
