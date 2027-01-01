import Foundation
import DGPluginModel

// What the user reads about plugin errors, in Russian or English. The host's messages stay English: plugins and
// diagnostics consume them, and the codes are stable while these texts may change.

private func dgPluginTr(_ russian: Bool, _ ru: String, _ en: String) -> String {
    return russian ? ru : en
}

/// The title of a plugin's notice. The plugin chooses its own name, so the title always says it is a plugin: a plugin
/// named «Telegram» must not show a notice that looks like Telegram's.
public func dgPluginNoticeTitle(pluginName: String?, russian: Bool) -> String {
    let prefix = dgPluginTr(russian, "Плагин", "Plugin")
    guard let pluginName, !pluginName.isEmpty else { return prefix }
    return prefix + " · " + pluginName
}

func dgPluginStartupMessage(_ reason: String, russian: Bool, restoredVersion: String? = nil) -> String? {
    let tr = { (ru: String, en: String) in dgPluginTr(russian, ru, en) }
    let cause: String
    switch reason {
    case "plugin startup timed out":
        cause = tr("Превышено время запуска плагина.", "The plugin took too long to start.")
    case "plugin startup memory limit":
        cause = tr("При запуске плагин превысил лимит памяти.", "The plugin exceeded its memory limit during startup.")
    case "plugin startup work limit":
        cause = tr("При запуске плагин превысил лимит вычислений.", "The plugin exceeded its processing limit during startup.")
    case "plugin startup script error":
        cause = tr("При запуске плагина произошла ошибка в скрипте.", "The plugin script reported an error during startup.")
    case "plugin startup incomplete":
        cause = tr("Плагин не завершил инициализацию.", "The plugin did not finish starting.")
    case "plugin activation failed", "plugin activation failed or exceeded its budget", "plugin could not start":
        cause = tr("Не удалось запустить плагин.", "The plugin failed to start.")
    default:
        return nil
    }
    if let version = restoredVersion {
        return cause + tr(" Восстановлена версия \(version). Включите её в разделе «Плагины».", " Version \(version) was restored. Enable it in Plugins.")
    }
    return cause + tr(" Повторите попытку. Если ошибка повторится, обратитесь к автору плагина.", " Try again. If the problem persists, contact the plugin author.")
}

/// The explanation of a failed plugin operation for an alert.
public func dgPluginErrorDescription(_ error: DGPluginError, russian: Bool) -> String {
    let tr = { (ru: String, en: String) in dgPluginTr(russian, ru, en) }
    if let message = dgPluginStartupMessage(error.message, russian: russian) { return message }
    switch error.message {
    case "only a newer reviewed version can replace this installation":
        return tr("Заменить установленный плагин можно только более новой версией.", "Only a newer version can replace this plugin.")
    case "finish removing the previous installation first":
        return tr("Сначала должно завершиться удаление прежней версии.", "Wait until the previous version is removed.")
    case "changing execution profile requires removing the old installation and its data":
        return tr("У новой версии другой профиль. Удалите старую версию вместе с её данными и установите плагин заново.", "The new version has another profile. Remove the old version with its data and install the plugin again.")
    case "at most two plugin settings screens may be open at once":
        return tr("Одновременно можно открыть настройки не более двух выключенных плагинов.", "Settings of at most two disabled plugins can be open at once.")
    case "grant required permissions before enabling this plugin", "required permissions were revoked":
        return tr("Сначала выдайте плагину обязательные разрешения.", "Grant the plugin its required permissions first.")
    case "installation limit reached":
        return tr("Установлено максимальное число плагинов (32).", "The limit of 32 installed plugins is reached.")
    case "no previous installed version is available":
        return tr("Предыдущей версии нет.", "There is no previous version.")
    case "previous version is not eligible for rollback":
        return tr("К предыдущей версии вернуться нельзя.", "The previous version cannot be restored.")
    default:
        break
    }
    switch error.code {
    case "permission_denied":
        return tr("Telegram или разрешения плагина не позволяют это действие.", "Telegram or the plugin's permissions do not allow this action.")
    case "scope_denied":
        return tr("Это действие недоступно здесь: в этом чате, для этого сообщения или без выделенного текста.", "This action is unavailable here: in this chat, for this message or without selected text.")
    case "rate_limited":
        return tr("Плагин выполняет действия слишком часто. Подождите немного.", "The plugin is acting too often. Wait a moment.")
    case "timeout", "validation_timeout":
        return tr("Время ожидания истекло.", "The operation timed out.")
    case "network_error":
        return tr("Не удалось связаться с сервисом.", "The service could not be reached.")
    case "interceptor_starting":
        return tr("Плагин обработки сообщений ещё запускается. Повторите отправку через минуту.", "The outgoing message plugin is restarting. Try sending again in a minute.")
    case "busy":
        return tr("Плагин ещё выполняет предыдущее действие. Попробуйте ещё раз.", "The plugin is still busy with a previous action. Try again.")
    case "stale_handle", "revision_conflict", "conflict":
        return tr("Данные изменились, пока плагин работал. Повторите действие.", "The data changed while the plugin was working. Try again.")
    case "feature_unavailable":
        return tr("Эта возможность недоступна в этой сборке или на этом экране.", "This feature is unavailable in this build or on this screen.")
    case "runtime_error":
        return tr("Плагин остановился из-за ошибки.", "The plugin stopped because of an error.")
    case "plugin_disabled":
        return tr("Плагин выключен или ещё запускается.", "The plugin is turned off or still starting.")
    case "ui_queue_full":
        return tr("Плагин занят. Последнее действие не выполнено. Повторите его через несколько секунд.", "The plugin is busy. Your last action was not applied. Try again in a few seconds.")
    case "quota_exceeded":
        return tr("Плагин превысил лимит.", "The plugin exceeded a limit.")
    case "storage_error":
        return tr("Не удалось сохранить данные плагинов.", "Plugin data could not be saved.")
    case "integrity_error":
        return tr("Файл плагина изменился после проверки. Откройте его снова.", "The plugin file changed after it was checked. Open it again.")
    case "schedule_required":
        return tr("Плагин не может отправить сообщение сразу из отложенных. Выберите время в поле ввода чата.", "Plugins cannot send immediately from Scheduled Messages. Choose a time in the chat composer.")
    case "send_failed":
        return tr("Сообщение не поставлено в очередь отправки.", "The message was not queued for sending.")
    case "edit_failed":
        return tr("Telegram не принял изменение сообщения.", "Telegram rejected the edit.")
    case "signature_mismatch":
        return tr("Подпись плагина не совпадает с его содержимым.", "The plugin's signature does not match its content.")
    case "incompatible":
        return tr("Плагин не подходит для этой версии Donutgram.", "The plugin does not fit this version of Donutgram.")
    case "source_revoked":
        return tr("Откройте «Плагины» → «Заблокированные издатели», чтобы разблокировать издателя.", "Open Plugins → Blocked publishers to unblock this publisher.")
    case "publisher_unverified":
        return tr("Для обновления нужны подписи обеих версий. Для переустановки удалите старую версию. Её настройки и данные во всех аккаунтах будут потеряны.", "Both versions must be signed to update. To reinstall, remove the old version. Its settings and data will be lost on all accounts.")
    case "publisher_changed":
        return tr("У новой версии другой издатель. Для переустановки удалите старую версию. Её настройки и данные во всех аккаунтах будут потеряны.", "The new version has another publisher. To reinstall, remove the old version. Its settings and data will be lost on all accounts.")
    case "download_failed":
        return tr("Не удалось загрузить файл плагина.", "The plugin file could not be downloaded.")
    case "package_too_large", "package_limit":
        return tr("Файл плагина больше 8 МБ.", "The plugin file is larger than 8 MB.")
    case "not_plugin":
        return tr("Этот файл не является плагином.", "This file is not a plugin.")
    case "empty_package":
        return tr("Файл плагина пуст. Запросите у автора полный файл.", "The plugin file is empty. Ask the author for the complete file.")
    case "invalid_argument":
        return tr("Недопустимое значение. Проверьте введённые данные и повторите действие.", "Invalid value. Check the input and try again.")
    case "invalid_metadata", "invalid_manifest", "invalid_archive", "invalid_entry", "invalid_source", "invalid_path",
         "invalid_signature", "unknown_field", "unsupported_resource", "invalid_permissions", "invalid_settings", "invalid_identity",
         "invalid_origin", "invalid_profile", "invalid_icon", "invalid_package":
        return tr("Файл плагина повреждён или не соответствует формату", "The plugin file is damaged or does not follow the format") + " (" + error.code + ")."
    default:
        return tr("Плагин сообщил об ошибке: ", "The plugin reported an error: ") + error.code
    }
}

/// A reason the host stored (a plugin's last error, an error-history entry or a persistence problem).
/// History entries start with their ISO 8601 time, which is kept.
public func dgPluginStoredReason(_ text: String, russian: Bool) -> String {
    if let space = text.firstIndex(of: " "), text[..<space].contains("T"), text[..<space].count >= 20 {
        return String(text[..<space]) + " " + dgPluginStoredReason(String(text[text.index(after: space)...]), russian: russian)
    }
    let tr = { (ru: String, en: String) in dgPluginTr(russian, ru, en) }
    if let message = dgPluginStartupMessage(text, russian: russian) { return message }
    switch text {
    case "plugin event handlers failed five times in a row":
        return tr("Обработчики событий плагина пять раз подряд завершились ошибкой.", "The plugin's event handlers failed five times in a row.")
    case "plugin event handler exceeded its budget or stopped", "plugin event handler failed or exceeded its budget":
        return tr("Обработчик событий превысил лимит или остановился.", "An event handler exceeded its limit or stopped.")
    case "outgoing message handler timed out":
        return tr("Обработка сообщения перед отправкой заняла слишком много времени.", "Processing a message before sending took too long.")
    case "outgoing message handler exceeded its budget or stopped", "outgoing message handler failed":
        return tr("Обработчик сообщений перед отправкой превысил лимит или остановился.", "The before-send handler exceeded its limit or stopped.")
    case "outgoing message handlers failed three times in a row":
        return tr("Обработчик сообщений перед отправкой три раза подряд завершился ошибкой.", "The before-send handler failed three times in a row.")
    case "plugin view-model transform exceeded its budget or stopped", "plugin view-model transform failed or exceeded its budget":
        return tr("Изменение экрана превысило лимит или остановилось.", "A screen transform exceeded its limit or stopped.")
    case "plugin view-model transforms repeatedly failed":
        return tr("Изменение экрана три раза подряд завершилось ошибкой.", "A screen transform failed three times in a row.")
    case "plugin command exceeded its budget or stopped", "plugin command failed or exceeded its budget":
        return tr("Команда плагина превысила лимит или остановилась.", "A plugin command exceeded its limit or stopped.")
    case "plugin interface callback exceeded its budget or stopped", "plugin interface callback failed":
        return tr("Действие на странице плагина превысило лимит или остановилось.", "An action on the plugin's page exceeded its limit or stopped.")
    case "the app closed unexpectedly while this plugin was running, so it was turned off":
        return tr("Приложение закрылось с ошибкой сразу после запуска плагина, поэтому он выключен. Включите его снова, если сбой не связан с ним.", "The app closed unexpectedly right after the plugin started, so it was turned off. Turn it on again if it was not the cause.")
    case "plugin state requires recovery; execution is stopped":
        return tr("Данные плагинов повреждены, выполнение остановлено.", "Plugin data needs recovery; execution is stopped.")
    case "unable to save the global switch; execution remains stopped for this session":
        return tr("Не удалось сохранить переключатель, плагины остановлены до перезапуска.", "The switch could not be saved; plugins stay stopped until a restart.")
    case "unable to save plugin data; its latest changes may be lost after a restart":
        return tr("Не удалось сохранить данные плагинов, последние изменения могут потеряться после перезапуска.", "Plugin data could not be saved; the latest changes may be lost after a restart.")
    default:
        return text
    }
}

/// The name of a capability as the user reads it, wherever a permission is shown or asked for.
func dgPluginPermissionTitle(_ permission: DGPluginPermission, russian: Bool) -> String {
    let title = dgPluginCapabilityTitle(permission.capability, russian: russian)
    let scope: String
    switch (permission.capability, permission.scope) {
    case ("ui.transform", "profile"): scope = dgPluginTr(russian, "профиль", "profile")
    case ("ui.transform", "chatList"):
        return dgPluginTr(russian, "Чтение названий чатов, счётчиков непрочитанных и статуса закрепления, сортировка и скрытие чатов", "Read chat names, unread counts and pinned status, reorder and hide chats")
    case ("ui.transform", "displayLinks"): scope = dgPluginTr(russian, "ссылки", "links")
    case ("ui.contribute", "settings"): scope = dgPluginTr(russian, "настройки", "settings")
    case ("ui.contribute", "composer"): scope = dgPluginTr(russian, "поле ввода", "composer")
    case ("ui.contribute", "selection"): scope = dgPluginTr(russian, "выделение", "selection")
    case ("ui.contribute", "messageMenu"): scope = dgPluginTr(russian, "меню сообщения", "message menu")
    case ("ui.contribute", "chatToolbar"): scope = dgPluginTr(russian, "панель чата", "chat toolbar")
    default: return title
    }
    return title + " · " + scope
}

private func dgPluginCapabilityTitle(_ capability: String, russian: Bool) -> String {
    let tr = { (ru: String, en: String) in dgPluginTr(russian, ru, en) }
    switch capability {
    case "ui.contribute": return tr("Команды и панели", "Commands and panels")
    case "ui.transform": return tr("Локальное оформление экранов", "Local screen appearance")
    case "theme.read": return tr("Текущая тема", "Current theme")
    case "theme.contribute": return tr("Локальные цвета и оформление", "Local colors and decorations")
    case "composer.read": return tr("Текст открытого черновика", "Text in the open draft")
    case "composer.transform": return tr("Изменение открытого черновика", "Change the open draft")
    case "messages.selection.read": return tr("Выделенный текст или всё выбранное сообщение", "Selected text or the whole message you choose")
    case "messages.read": return tr("Сообщения в выбранных чатах", "Messages in selected chats")
    case "chats.metadata.read": return tr("Названия выбранных чатов", "Selected chat names")
    case "peers.read": return tr("Данные выбранных контактов", "Selected contact details")
    case "storage.local": return tr("Собственные локальные данные", "Own local data")
    case "network.public": return tr("Публичные интернет-сервисы", "Public internet services")
    case "translation.request": return tr("Перевод выбранного текста", "Translate selected text")
    case "navigation.open": return tr("Открытие разрешённых экранов", "Open allowed screens")
    case "notifications.local": return tr("Локальные уведомления", "Local notifications")
    case "files.userSelected": return tr("Выбранный вами файл", "File you choose")
    case "messages.compose": return tr("Подготовка сообщения", "Prepare a message")
    case "messages.send": return tr("Отправка по команде плагина в чате", "Send from a plugin command in the chat")
    case "messages.edit": return tr("Замена текста выбранных сообщений, форматирование не сохраняется", "Replace the text of messages you choose; formatting is not kept")
    case "messages.delete": return tr("Удаление выбранных сообщений у всех", "Delete selected messages for everyone")
    case "messages.intercept": return tr("Изменение текста перед отправкой", "Change text before sending")
    case "messages.sendInteractive": return tr("Отправка с вашим подтверждением", "Send with your confirmation")
    default: return capability
    }
}

/// Whether a permission is required, followed by the exact services a network permission reaches: the reason is the
/// plugin's own text, the origins are what the host enforces.
func dgPluginPermissionDetail(_ permission: DGPluginPermission, required: Bool, russian: Bool) -> String {
    let kind = required ? dgPluginTr(russian, "Обязательное", "Required") : dgPluginTr(russian, "Необязательное", "Optional")
    return permission.origins.isEmpty ? kind : kind + " · " + permission.origins.joined(separator: ", ")
}
