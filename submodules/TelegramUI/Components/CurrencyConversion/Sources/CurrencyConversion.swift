import DGSimpleSettings
import Foundation
import SwiftSignalKit

public final class CurrencyConversion {
    public static let shared = CurrencyConversion()

    private static let ratesKey = "CurrencyConversion.rates"
    private static let ratesDateKey = "CurrencyConversion.ratesDate"
    private static let ratesLifetime: Double = 12.0 * 60.0 * 60.0

    private let ratesValue = Atomic<[String: Double]?>(value: nil)
    private var settingsObserver: NSObjectProtocol?
    private var isLoadingRates = false
    private var previousSelection = (false, "")
    private var lastFiatAttempt: TimeInterval = 0
    private var lastCryptoAttempt: TimeInterval = 0
    private var cryptoRates: [String: (Double, TimeInterval)] = [:]
    private static let coins = ["the-open-network": "GRAM", "tether": "USDT", "bitcoin": "BTC", "ethereum": "ETH", "usd-coin": "USDC", "solana": "SOL"]
    public static let ratesUpdated = Notification.Name("donutgram.currency.ratesUpdated")

    private func refreshCrypto(now: TimeInterval) {
        guard now - self.lastCryptoAttempt >= 300 else { return }
        guard let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=the-open-network,tether,bitcoin,ethereum,usd-coin,solana&vs_currencies=usd&include_last_updated_at=true") else { return }
        self.lastCryptoAttempt = now
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let values = try? JSONDecoder().decode([String: [String: Double]].self, from: data) else { return }
            var quotes: [String: (Double, TimeInterval)] = [:]
            for (id, code) in CurrencyConversion.coins {
                guard let price = values[id]?["usd"], price > 0, let timestamp = values[id]?["last_updated_at"] else { continue }
                quotes[code] = (1 / price, timestamp)
            }
            let updated = quotes
            Queue.mainQueue().async {
                guard let self, self.isEnabled, !updated.isEmpty else { return }
                self.cryptoRates = updated
                NotificationCenter.default.post(name: CurrencyConversion.ratesUpdated, object: self)
            }
        }.resume()
    }

    private var animatedKeys = Set<String>()

    private init() {
        let _ = self.ratesValue.swap(UserDefaults.standard.dictionary(forKey: CurrencyConversion.ratesKey) as? [String: Double])
    }

    public func start() {
        guard self.settingsObserver == nil else { return }
        self.settingsObserver = NotificationCenter.default.addObserver(forName: DGSimpleSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if !self.isEnabled {
                self.lastCryptoAttempt = 0
                self.lastFiatAttempt = 0
            }
            self.refreshRatesIfNeeded()
            let state = (self.isEnabled, self.targetCurrency)
            if self.previousSelection != state {
                self.previousSelection = state
                NotificationCenter.default.post(name: CurrencyConversion.ratesUpdated, object: self)
            }
        }
        self.refreshRatesIfNeeded()
    }

    public var isEnabled: Bool { DGSimpleSettings.shared.convertPrices }

    public var targetCurrency: String {
        let code = DGSimpleSettings.shared.priceCurrency
        return code.isEmpty ? CurrencyConversion.regionCurrency : code
    }

    public static var regionCurrency: String {
        return Locale.current.currencyCode ?? "USD"
    }

    public var availableCurrencies: [String] {
        let rates = self.ratesValue.with { $0 } ?? [:]
        return NSLocale.commonISOCurrencyCodes.filter { rates.isEmpty || rates[$0] != nil }
    }

    public var hasRates: Bool {
        return self.ratesValue.with { $0 } != nil
    }

    public func refreshRatesIfNeeded() {
        guard self.isEnabled else { return }
        let now = Date().timeIntervalSince1970
        self.refreshCrypto(now: now)
        guard now - self.lastFiatAttempt >= 60 else { return }
        let date = UserDefaults.standard.double(forKey: CurrencyConversion.ratesDateKey)
        if self.hasRates && Date().timeIntervalSince1970 - date < CurrencyConversion.ratesLifetime {
            return
        }
        if self.isLoadingRates {
            return
        }
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else {
            return
        }
        self.lastFiatAttempt = now
        self.isLoadingRates = true
        URLSession.shared.dataTask(with: url, completionHandler: { [weak self] data, _, _ in
            var rates: [String: Double] = [:]
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let values = json["rates"] as? [String: Any] {
                for (code, value) in values {
                    if let number = value as? NSNumber, number.doubleValue > 0.0 {
                        rates[code] = number.doubleValue
                    }
                }
            }
            Queue.mainQueue().async {
                guard let self else {
                    return
                }
                self.isLoadingRates = false
                if !self.isEnabled || rates.isEmpty {
                    return
                }
                let _ = self.ratesValue.swap(rates)
                UserDefaults.standard.set(rates, forKey: CurrencyConversion.ratesKey)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: CurrencyConversion.ratesDateKey)
                NotificationCenter.default.post(name: CurrencyConversion.ratesUpdated, object: self)
            }
        }).resume()
    }

    public func convert(_ value: Double, from currency: String, to target: String) -> Double? {
        guard self.isEnabled, value.isFinite else { return nil }
        let now = Date().timeIntervalSince1970
        let rates = self.ratesValue.with { $0 }
        func rate(_ code: String) -> Double? {
            if code == "USD" { return 1 }
            if CurrencyConversion.coins.values.contains(code) {
                guard let (price, date) = self.cryptoRates[code], abs(now - date) < 1800 else { return nil }
                return price
            }
            guard abs(now - UserDefaults.standard.double(forKey: CurrencyConversion.ratesDateKey)) < 172800 else { return nil }
            return rates?[code]
        }
        guard let from = rate(currency), let to = rate(target), from > 0, to > 0 else { return nil }
        let result = value / from * to
        return result.isFinite ? result : nil
    }

    public func convertedValue(_ amount: MessageCurrencyAmount) -> (value: Double, currency: String)? {
        let target = self.targetCurrency
        if amount.currency == target {
            return nil
        }
        guard let value = self.convert(amount.value, from: amount.currency, to: target) else {
            return nil
        }
        return (value, target)
    }

    public static func format(_ value: Double, currency: String, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        if CurrencyConversion.coins.values.contains(currency) {
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = value < 1 ? 9 : 4
            formatter.minimumFractionDigits = 0
            let amount = formatter.string(from: NSNumber(value: value)) ?? String(value)
            return amount + " " + currency
        }
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = value >= 100.0 ? 0 : formatter.maximumFractionDigits
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? "\(value) \(currency)"
    }

    public static func name(_ currency: String, locale: Locale = .current) -> String {
        guard let name = locale.localizedString(forCurrencyCode: currency), let first = name.first else {
            return currency
        }
        return String(first).uppercased(with: locale) + name.dropFirst()
    }

    public func shouldAnimateHighlight(key: String) -> Bool {
        return self.animatedKeys.insert(key).inserted
    }
}
