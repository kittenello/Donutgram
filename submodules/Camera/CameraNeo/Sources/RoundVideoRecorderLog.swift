import Foundation
import TelegramCore

// Donutgram: log round video recorder failures in the app log (sent from Debug ▸ Send Logs), so a round video that
// closes by itself can be diagnosed without a device attached.
func roundVideoRecorderLog(_ text: @autoclosure () -> String) {
    Logger.shared.log("RoundVideoRecorder", text())
}
