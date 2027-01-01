import Foundation
import DGPluginModel
import DGPluginInstaller
import DGPluginRuntime
import DGPluginNetwork

private struct DGPluginAccountRecord: Codable {
    var enabled = false
    var needsUpdateConsent: Bool?
    var grants: [DGPluginPermission] = []
    var deniedSettingsPermissions: Set<String>?
    var settings: [String: DGPluginJSON] = [:]
    var storage: [String: DGPluginJSON] = [:]
    var failures = 0
    var lastError: String?
    var diagnostics: [String]?
}

private struct DGPluginStoredRecord: Codable {
    let id: String
    var manifest: DGPluginManifest
    var digest: String
    var publisherIdentity: String
    var trust: String
    var fileName: String
    var removing = false
    var accounts: [String: DGPluginAccountRecord] = [:]
    var previous: DGPluginPreviousVersion?
    /// True from an update until the updated version first activates; only then does a failed activation roll back.
    /// Optional so that state files written before it existed still decode.
    var updateUnconfirmed: Bool?
}

private struct DGPluginPreviousVersion: Codable {
    let manifest: DGPluginManifest
    let digest: String
    let publisherIdentity: String
    let trust: String
    let fileName: String
    var accounts: [String: DGPluginAccountRecord]
}

private struct DGPluginDeviceState: Codable {
    var schemaVersion = 1
    var globallyEnabled = true
    var installations: [DGPluginStoredRecord] = []
    var revokedPublishers: [String]?
}

public typealias DGPluginNativeRequest = (String, String, DGPluginJSON, @escaping () -> Bool, @escaping (Result<DGPluginJSON, DGPluginError>) -> Void) -> Void

public typealias DGPluginNativeRenderer = (String, DGPluginJSON, String, @escaping () -> Bool, @escaping (String) -> Data?, @escaping (String, DGPluginJSON) -> Void, @escaping () -> Void) -> Result<() -> Void, DGPluginError>

private final class DGPluginRateLimits {
    var requests = 0
    var windowStart = ProcessInfo.processInfo.systemUptime
    var networkCount = 0
    var messageActionTimes: [TimeInterval] = []
    var noticeTimes: [TimeInterval] = []
    var retryScheduled = false
    let pendingInterceptor = UUID()

    func refresh(at now: TimeInterval) {
        if now - windowStart >= 60 {
            windowStart = now
            requests = 0
            networkCount = 0
        }
    }
}

private final class DGPluginExecution {
    let limits: DGPluginRateLimits

    init(limits: DGPluginRateLimits) {
        self.limits = limits
    }

    var settingsOnly = false
    let generation = UUID()
    var runtime: DGPluginRuntime?
    var state: DGPluginState = .starting
    var gestureUntil = 0.0
    var commandEpoch = UUID()
    var chatCommandRequest: DGPluginNativeRequest?
    var commandRenderer: DGPluginNativeRenderer?
    var commandCurrent: (() -> Bool)?
    struct PageContext {
        let current: () -> Bool
        let request: DGPluginNativeRequest?
        let render: DGPluginNativeRenderer
        let report: ((String, String, DGPluginError) -> Void)?
    }
    var pageContexts: [UUID: PageContext] = [:]
    var callbackContext: PageContext?
    var commands: [DGPluginCommandDescriptor] = []
    var contributions: [String: DGPluginJSON] = [:]
    var subscriptions = Set<String>()
    var cleanup: [() -> Void] = []
    var busy = true
    var assetFiles: [String: Data] = [:]
    var assets: [String: Data] = [:]
    var assetHandles: [String: String] = [:]
    private let pageLock = NSLock()
    private var visibleTokens: [String: UUID] = [:]
    var pageTokens: [String: UUID] = [:] {
        didSet {
            pageLock.lock()
            visibleTokens = pageTokens
            pageContexts = pageContexts.filter { pageTokens.values.contains($0.key) }
            pageLock.unlock()
        }
    }
    func pageIsCurrent(_ id: String, token: UUID) -> Bool {
        pageLock.lock()
        defer { pageLock.unlock() }
        return visibleTokens[id] == token
    }
    var pageCleanup: [String: () -> Void] = [:]
    var pagesPending = Set<String>()
    /// Pages that closed while a render of the same id was on its way: they share its token, so the render decides.
    var pagesClosedDuringRender = Set<String>()
    var networkRequests: [UUID: () -> Void] = [:]
    var nativeCleanup: [UUID: () -> Void] = [:]
    var transforms: [String: DGPluginRegisteredTransform] = [:]
    var pendingTransforms: [String: DGPluginPendingTransform] = [:]
    var refreshAfterQuota = false
    var lastTransformSettingsWrite: TimeInterval?
    var storageTransformTimes: [TimeInterval] = []
    var events: [(String, String)] = []
    var startupEnvironment: [String: DGPluginJSON] = [:]
    var uiCallbacks: [DGPluginPendingUICallback] = []
    var activeUIEdit: DGPluginPendingUICallback?
    var finishingSettings = false
    var editingClosedPage: Bool {
        guard let edit = activeUIEdit else { return false }
        return finishingSettings || pageTokens[edit.pageId] != edit.pageToken
    }
    var lastUIEvent: (page: UUID, time: TimeInterval)?
    var eventFailures = 0
    var deliveringEvent = false
    var eventQuotaHit = false
    var eventResumeScheduled = false
    var themeTokens: DGPluginJSON = .object([:])
    /// Running estimate of the account storage's encoded size, computed on first use.
    var storageBytes: Int?
}

private struct DGPluginPendingUICallback {
    let pageId: String
    let pageToken: UUID
    let callbackId: String
    let value: DGPluginJSON
    let isEdit: Bool
    let nodeId: String
    let onError: (DGPluginError) -> Void
    /// When the user acted: a callback's native gesture is counted from here, not from its delivery.
    let tappedAt: TimeInterval
}

private final class DGPluginRegisteredTransform {
    let token = UUID()
    let id: String
    let slot: String
    let priority: Int
    var failures = 0

    init(id: String, slot: String, priority: Int) {
        self.id = id
        self.slot = slot
        self.priority = priority
    }
}

private final class DGPluginOutgoingOperation {
    var finished = false
    /// The plugin of the current step, while it waits for its runtime or runs; a failure of the operation names it.
    var currentInstallation: String?
    var waitingForRuntime = false
}

private final class DGPluginViewRevision {
    var value: UInt64
    init(_ value: UInt64) { self.value = value }
}

private final class DGPluginPendingTransform {
    var viewRevision: DGPluginViewRevision?
    let registrationId: String
    let slot: String
    let input: DGPluginJSON
    var result: DGPluginJSON?
    var requestLimitReached = false
    var wroteStorage = false
    init(registrationId: String, slot: String, input: DGPluginJSON) { self.registrationId = registrationId; self.slot = slot; self.input = input }
}

/// One plugin runtime that has just started for one account. The set of them is kept on disk from the start
/// until ten seconds after a successful activation (or until the plugin stops), so a launch after a crash can
/// tell which plugins were starting and turn them off instead of starting them again (a plugin that crashes
/// the app in `activate` or in the events right after would otherwise crash every launch). A crash later on
/// is not blamed on the running plugins.
private struct DGPluginRunningMarker: Codable, Hashable {
    let account: String
    let installation: String
}

private final class DGPluginCoordinator {
    static let shared = DGPluginCoordinator()
    static let interruptedMessage = "the app closed unexpectedly while this plugin was running, so it was turned off"
    let queue = DispatchQueue(label: "donutgram.plugins.host")
    let root: URL
    var state = DGPluginDeviceState() { didSet { stateBytes = nil } }
    var stateBytes: Int?
    private static let stateLimit = 32 * 1024 * 1024
    private static let recoveryLimit = stateLimit + 64 * 1024
    private var persistedSize = 0
    private var thumbnails: [String: Data] = [:]

    func cacheIcon(_ package: DGVerifiedPluginPackage) {
        guard package.manifest.icon != nil else { return }
        if let data = package.iconData, data.count <= 262144 {
            thumbnails[package.digest] = data
        } else {
            thumbnails[package.digest] = Data()
        }
    }

    func icon(_ record: DGPluginStoredRecord) -> Data? {
        guard !record.removing, record.manifest.icon != nil else { return nil }
        if thumbnails[record.digest] == nil {
            if let verified = try? package(record) {
                cacheIcon(verified)
            } else {
                thumbnails[record.digest] = Data()
            }
        }
        guard let data = thumbnails[record.digest], !data.isEmpty else { return nil }
        return data
    }
    private var runningMarkers = Set<DGPluginRunningMarker>()
    private var markersDirty = false
    private var markerRetryToken: UUID?
    var activeAccountKey: String?
    // The app reports the foreground once it becomes active (setForegroundActive), after the account is activated:
    // starting as true would start every enabled plugin on a background launch and stop it right after. The test hosts
    // only activate an account.
    #if DG_PLUGIN_TESTS
    var foreground = true
    #else
    var foreground = false
    #endif
    var powerSaving = false
    var startupError: DGPluginError?
    var persistenceError: String?
    /// Set when a deferred save of plugin-written data failed; cleared by the next successful save.
    var deferredSaveError: String?
    private var savePending = false
    private var saveScheduled = false
    private var retryToken: UUID?
    private var retryIndex = 0
    #if DG_PLUGIN_TESTS
    var testIOFailure: String? = ProcessInfo.processInfo.environment["DG_PLUGIN_TEST_IO_FAILURE"]
    #endif

    private init() {
        #if DG_PLUGIN_TESTS
        guard let testRoot = ProcessInfo.processInfo.environment["DG_PLUGIN_TEST_ROOT"], !testRoot.isEmpty else { preconditionFailure("isolated plugin test root is required") }
        self.root = URL(fileURLWithPath: testRoot, isDirectory: true).standardizedFileURL
        #else
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.root = support.appendingPathComponent("DonutgramPlugins", isDirectory: true)
        #endif
        // The first use comes from the main thread at launch; reading and recovering the state (up to 32 MiB)
        // runs on the queue instead, and every later operation is queued behind it.
        queue.async { self.load() }
    }

    private func load() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var excludedRoot = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excludedRoot.setResourceValues(values)
            let path = root.appendingPathComponent("state.json")
            if FileManager.default.fileExists(atPath: path.path) {
                let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
                persistedSize = (attributes[.size] as? NSNumber)?.intValue ?? Int.max
                guard persistedSize <= Self.recoveryLimit else {
                    throw DGPluginError(code: "quota_exceeded", message: "plugin state exceeds its limit")
                }
                state = try JSONDecoder().decode(DGPluginDeviceState.self, from: Data(contentsOf: path))
                guard state.schemaVersion == 1, state.installations.count <= 32 else {
                    throw DGPluginError(code: "incompatible", message: "unsupported plugin state")
                }
                guard Set(state.installations.map { $0.id }).count == state.installations.count else {
                    throw DGPluginError(code: "invalid_argument", message: "duplicate installation records")
                }
                for record in state.installations {
                    guard UUID(uuidString: record.id) != nil, record.digest.count == 64, record.digest.allSatisfy({ $0.isHexDigit }) else {
                        throw DGPluginError(code: "invalid_argument", message: "invalid installation identity")
                    }
                }
                var changed = false
                for index in state.installations.indices.reversed() where state.installations[index].removing {
                    do {
                        try cleanupFiles(state.installations[index])
                        state.installations.remove(at: index)
                        changed = true
                    } catch {
                        continue
                    }
                }
                if recoverInterruptedRuns() { changed = true }
                if changed { try persist(recovering: true) }
                try? FileManager.default.removeItem(at: runningMarkersURL)
            }
        } catch {
            startupError = DGPluginError(code: "storage_error", message: "plugin state requires recovery; execution is stopped")
            state.globallyEnabled = false
        }
    }

    /// Storage and settings that plugin code writes are saved together half a second later instead of once per
    /// call: every save writes the whole state file. Management operations keep saving at once, and leaving the
    /// foreground saves what is pending.
    func scheduleSave() {
        savePending = true
        retryToken = nil
        retryIndex = 0
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) {
            self.saveScheduled = false
            self.saveIfPending()
        }
    }

    func saveIfPending() {
        guard savePending else { return }
        let recovering = deferredSaveError != nil || persistenceError != nil
        do {
            try persist()
            if recovering { publishAll() }
        } catch {
            deferredSaveError = "unable to save plugin data; its latest changes may be lost after a restart"
            publishAll()
            let delays: [TimeInterval] = [1, 2, 4]
            guard !saveScheduled, retryToken == nil, retryIndex < delays.count else { return }
            let token = UUID()
            retryToken = token
            let delay = delays[retryIndex]
            retryIndex += 1
            queue.asyncAfter(deadline: .now() + delay) {
                guard self.retryToken == token else { return }
                self.retryToken = nil
                self.saveIfPending()
            }
        }
    }

    func persist(recovering: Bool = false) throws {
        guard startupError == nil else { throw startupError! }
        try testFailure("persist")
        let data = try JSONEncoder().encode(state)
        let limit = recovering ? Self.recoveryLimit : max(Self.stateLimit, persistedSize)
        guard data.count <= limit else { throw DGPluginError(code: "quota_exceeded", message: "plugin state exceeds its limit") }
        try data.write(to: root.appendingPathComponent("state.json"), options: .atomic)
        savePending = false
        retryToken = nil
        retryIndex = 0
        persistedSize = data.count
        stateBytes = data.count
        persistenceError = nil
        deferredSaveError = nil
    }

    var runningMarkersURL: URL { return root.appendingPathComponent("running.json") }

    /// Turns off every plugin that was starting (or had started less than ten seconds before) when the previous
    /// process ended without stopping it.
    /// Returns whether a record changed.
    func recoverInterruptedRuns() -> Bool {
        let url = runningMarkersURL
        guard let data = try? Data(contentsOf: url) else { return false }
        guard data.count <= 65536, let markers = try? JSONDecoder().decode([DGPluginRunningMarker].self, from: data) else { return false }
        let entry = ISO8601DateFormatter().string(from: Date()) + " " + Self.interruptedMessage
        var changed = false
        for marker in markers {
            guard let index = state.installations.firstIndex(where: { $0.id == marker.installation }),
                  var account = state.installations[index].accounts[marker.account], account.enabled else { continue }
            account.enabled = false
            account.failures += 1
            account.lastError = Self.interruptedMessage
            account.diagnostics = Array(((account.diagnostics ?? []) + [entry]).suffix(20))
            state.installations[index].accounts[marker.account] = account
            changed = true
        }
        return changed
    }

    func markRunning(_ marker: DGPluginRunningMarker) throws {
        guard runningMarkers.insert(marker).inserted else { return }
        do { try writeRunningMarkers() }
        catch { runningMarkers.remove(marker); throw error }
    }

    func clearRunning(_ marker: DGPluginRunningMarker) {
        guard runningMarkers.remove(marker) != nil else { return }
        markersDirty = true
        flushRunningMarkers()
    }

    func flushRunningMarkers(attempt: Int = 0) {
        guard markersDirty else { return }
        do {
            try writeRunningMarkers()
        } catch {
            let delays: [TimeInterval] = [0.5, 1, 2, 4]
            guard markerRetryToken == nil, attempt < delays.count else { return }
            let token = UUID()
            markerRetryToken = token
            queue.asyncAfter(deadline: .now() + delays[attempt]) {
                guard self.markerRetryToken == token else { return }
                self.markerRetryToken = nil
                self.flushRunningMarkers(attempt: attempt + 1)
            }
        }
    }

    private func writeRunningMarkers() throws {
        try testFailure("runningWrite")
        let url = runningMarkersURL
        if runningMarkers.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            let markers = runningMarkers.sorted { ($0.account, $0.installation) < ($1.account, $1.installation) }
            let data = try JSONEncoder().encode(markers)
            try data.write(to: url, options: .atomic)
        }
        markersDirty = false
        markerRetryToken = nil
    }

    func packageURL(_ record: DGPluginStoredRecord) -> URL {
        return root.appendingPathComponent(record.id, isDirectory: true).appendingPathComponent(record.digest + ".package")
    }

    func package(_ record: DGPluginStoredRecord) throws -> DGVerifiedPluginPackage {
        let url = packageURL(record)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 8 * 1024 * 1024 else {
            throw DGPluginError(code: "quota_exceeded", message: "stored package exceeds its limit")
        }
        let result = try DGPluginInstaller.preview(data: Data(contentsOf: url), fileName: record.fileName)
        guard result.digest == record.digest, result.manifest == record.manifest, result.publisherIdentity == record.publisherIdentity else {
            throw DGPluginError(code: "integrity_error", message: "installed package changed after verification")
        }
        return result
    }

    func cleanupFiles(_ record: DGPluginStoredRecord) throws {
        try testFailure("cleanup")
        let directory = root.appendingPathComponent(record.id, isDirectory: true).standardizedFileURL
        guard UUID(uuidString: record.id) != nil, directory.deletingLastPathComponent() == root.standardizedFileURL else {
            throw DGPluginError(code: "invalid_argument", message: "invalid package removal path")
        }
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        thumbnails.removeValue(forKey: record.digest)
        if let previous = record.previous {
            thumbnails.removeValue(forKey: previous.digest)
        }
    }

    func pruneVersions(_ record: DGPluginStoredRecord) throws {
        let referenced = Set(state.installations.flatMap { [$0.digest, $0.previous?.digest].compactMap { $0 } })
        thumbnails = thumbnails.filter { referenced.contains($0.key) }
        let directory = packageURL(record).deletingLastPathComponent()
        let retained = Set([record.digest, record.previous?.digest].compactMap { $0 }.map { $0 + ".package" })
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            let name = url.lastPathComponent
            guard name.hasSuffix(".package"), name.count == 72, name.dropLast(8).allSatisfy({ $0.isHexDigit }), !retained.contains(name), url.deletingLastPathComponent() == directory else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    func publishAll() {
        for manager in DGPluginManager.allManagers() { manager.publish() }
    }

    func testFailure(_ operation: String) throws {
        #if DG_PLUGIN_TESTS
        if testIOFailure == operation {
            testIOFailure = nil
            throw DGPluginError(code: "storage_error", message: "injected plugin storage failure")
        }
        #endif
    }

    func stopAll(id: String? = nil) {
        for manager in DGPluginManager.allManagers() {
            if let id = id { manager.stop(id: id) } else { manager.stopAll() }
        }
    }
}

/// Whether any running plugin transforms a local view model, and the revision of the cached results.
/// Screens compare it to decide when they need to rebuild; it changes only when a transform appears,
/// disappears or its cached results are invalidated.
public struct DGPluginViewTransformState: Equatable {
    public let active: Bool
    public let revision: UInt64

    public init(active: Bool, revision: UInt64) {
        self.active = active
        self.revision = revision
    }

    /// True when a screen showing `previous` has to rebuild to show `self`.
    public func requiresUpdate(from previous: DGPluginViewTransformState?) -> Bool {
        guard let previous else { return self.active }
        return self.active != previous.active || (self.active && self.revision != previous.revision)
    }
}

public struct DGPluginInstallReview {
    fileprivate let id: String?
    fileprivate let digest: String?
    fileprivate let grants: Set<String>

    public init(existing: DGPluginInstallation?) {
        self.id = existing?.id
        self.digest = existing?.digest
        self.grants = Set((existing?.grants ?? []).map(DGPluginPolicy.permissionKey))
    }
}

public final class DGPluginManager {
    private static let registryLock = NSLock()
    private static var registry: [String: DGPluginManager] = [:]
    private static var removedKeys = Set<String>()
    private var removed = false
    private let coordinator = DGPluginCoordinator.shared
    private let accountKey: String
    private let snapshotLock = NSLock()
    private var snapshotInstallations: [DGPluginInstallation] = []
    private var snapshotCommands: [DGPluginCommandDescriptor] = []
    private var snapshotIcons: [String: Data] = [:]
    private var snapshotEnabled = true
    private var snapshotPowerSaving = false
    private var snapshotRollbackIds = Set<String>()
    private var snapshotPersistenceError: String?
    private var snapshotTransformSlots = Set<String>()
    private var snapshotViewRevision: UInt64 = 0
    private var snapshotInterceptors: [UUID] = []
    private var snapshotOutgoingReady = false
    private var snapshotPublishers: [String: String] = [:]
    private var snapshotBlockedPublishers: [String] = []
    private var consoleLines: [String: [String]] = [:]
    private var consoleObservers: [UUID: (String, () -> Void)] = [:]
    private var pendingConsoleUpdates = Set<String>()
    private static let logTime = ISO8601DateFormatter()
    private var snapshotDiagnostics: [String: [String]] = [:]
    private var viewModelCache: [String: DGPluginJSON] = [:]
    private var viewModelRevision: UInt64 = 0
    private var slotRevisions: [String: UInt64] = [:]
    private var snapshotSlotRevisions: [String: UInt64] = [:]
    private var activeChatCount = 0
    private var pendingViewModels: [String: [() -> Void]] = [:]
    private var viewRetries: [() -> Void] = []
    private var needsViewRefresh = false
    private var viewRefreshRevision: UInt64 = 0
    private var deferredViewUpdates: [String: [() -> Void]] = [:]
    private var observers: [UUID: () -> Void] = [:]
    private var executions: [String: DGPluginExecution] = [:]
    private var rateLimits: [String: DGPluginRateLimits] = [:]
    /// The open settings screens of each installation. They belong to the manager, not to a runtime: leaving the
    /// foreground stops every runtime, and reconcile starts a settings session again while one of its screens is open.
    private var settingsOwners: [String: Set<UUID>] = [:]
    private var adapter: DGPluginNativeRequest?
    private struct NativeBinding {
        let owner: UUID
        let request: DGPluginNativeRequest
        let render: DGPluginNativeRenderer?
        let callbackError: ((String, String, DGPluginError) -> Void)?
    }
    private var nativeBindings: [NativeBinding] = []
    private var callbackErrorAdapter: ((String, String, DGPluginError) -> Void)?
    private var renderAdapter: DGPluginNativeRenderer?
    private var environment: [String: DGPluginJSON] = ["clientVersion": .string(DGPluginClientVersion.current), "locale": .string("en"), "appearance": .string("light"), "lowPowerMode": .bool(false)]

    public var nativeRequest: DGPluginNativeRequest? {
        get { snapshotLock.lock(); defer { snapshotLock.unlock() }; return nativeBindings.last?.request ?? adapter }
        set { snapshotLock.lock(); nativeBindings.removeAll(); adapter = newValue; snapshotLock.unlock() }
    }

    public func bindNativeRequest(owner: UUID, render: DGPluginNativeRenderer? = nil, callbackError: ((String, String, DGPluginError) -> Void)? = nil, request: @escaping DGPluginNativeRequest) {
        snapshotLock.lock()
        nativeBindings.removeAll { $0.owner == owner }
        nativeBindings.append(NativeBinding(owner: owner, request: request, render: render, callbackError: callbackError))
        snapshotLock.unlock()
    }

    public func unbindNativeRequest(owner: UUID) {
        snapshotLock.lock()
        nativeBindings.removeAll { $0.owner == owner }
        snapshotLock.unlock()
    }

    public var nativeRender: DGPluginNativeRenderer? {
        get { snapshotLock.lock(); defer { snapshotLock.unlock() }; return nativeBindings.last?.render ?? renderAdapter }
        set { snapshotLock.lock(); renderAdapter = newValue; snapshotLock.unlock() }
    }

    public var nativeCallbackError: ((String, String, DGPluginError) -> Void)? {
        get { snapshotLock.lock(); defer { snapshotLock.unlock() }; return nativeBindings.last?.callbackError ?? callbackErrorAdapter }
        set { snapshotLock.lock(); callbackErrorAdapter = newValue; snapshotLock.unlock() }
    }

    #if DG_PLUGIN_TESTS
    public func setTestRequestWindow(id: String, requests: Int, remaining: TimeInterval) {
        coordinator.queue.sync {
            self.executions[id]?.limits.requests = requests
            self.executions[id]?.limits.windowStart = ProcessInfo.processInfo.systemUptime + remaining - 60
        }
    }

    public static func setTestIOFailure(_ operation: String?, completion: @escaping () -> Void) {
        let coordinator = DGPluginCoordinator.shared
        coordinator.queue.async { coordinator.testIOFailure = operation; DispatchQueue.main.async(execute: completion) }
    }
    #endif

    public static func shared(accountKey: String) -> DGPluginManager {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let manager = registry[accountKey] { return manager }
        let manager = DGPluginManager(accountKey: accountKey)
        if removedKeys.contains(accountKey) {
            manager.removed = true
            return manager
        }
        registry[accountKey] = manager
        manager.coordinator.queue.async { manager.publish() }
        return manager
    }

    fileprivate static func allManagers() -> [DGPluginManager] {
        registryLock.lock(); defer { registryLock.unlock() }
        return Array(registry.values)
    }

    private init(accountKey: String) {
        self.accountKey = accountKey
    }

    public static func removeAccount(key: String) {
        let coordinator = DGPluginCoordinator.shared
        coordinator.queue.async {
            discardAccount(key: key, coordinator: coordinator)
            coordinator.stateBytes = nil
            coordinator.scheduleSave()
            coordinator.saveIfPending()
            coordinator.publishAll()
        }
    }

    public static func reconcileAccounts(retaining keys: Set<String>) {
        let coordinator = DGPluginCoordinator.shared
        coordinator.queue.async {
            var stale = Set<String>()
            for record in coordinator.state.installations {
                stale.formUnion(record.accounts.keys)
                if let previous = record.previous { stale.formUnion(previous.accounts.keys) }
            }
            stale.subtract(keys)
            guard !stale.isEmpty else { return }
            for key in stale { discardAccount(key: key, coordinator: coordinator) }
            coordinator.stateBytes = nil
            coordinator.scheduleSave()
            coordinator.saveIfPending()
            coordinator.publishAll()
        }
    }

    private static func discardAccount(key: String, coordinator: DGPluginCoordinator) {
        registryLock.lock()
        removedKeys.insert(key)
        let manager = registry.removeValue(forKey: key)
        registryLock.unlock()
        manager?.removed = true
        manager?.stopAll()
        manager?.settingsOwners.removeAll()
        manager?.rateLimits.removeAll()
        if coordinator.activeAccountKey == key { coordinator.activeAccountKey = nil }
        for index in coordinator.state.installations.indices {
            coordinator.state.installations[index].accounts.removeValue(forKey: key)
            coordinator.state.installations[index].previous?.accounts.removeValue(forKey: key)
        }
        if let manager {
            manager.snapshotLock.lock()
            manager.consoleLines.removeAll()
            manager.snapshotInstallations.removeAll()
            manager.snapshotCommands.removeAll()
            manager.snapshotDiagnostics.removeAll()
            manager.nativeBindings.removeAll()
            manager.adapter = nil
            manager.renderAdapter = nil
            manager.callbackErrorAdapter = nil
            manager.snapshotLock.unlock()
        }
    }

    private func requireAccount() throws {
        if removed { throw DGPluginError(code: "cancelled", message: "account was removed") }
    }

    public static func handleMemoryWarning() {
        DGPluginCoordinator.shared.queue.async {
            for manager in allManagers() {
                manager.snapshotLock.lock()
                manager.viewModelCache.removeAll()
                manager.snapshotLock.unlock()
                for execution in manager.executions.values {
                    execution.runtime?.collectGarbage()
                }
            }
        }
    }

    public static func activateAccount(key: String?) {
        let coordinator = DGPluginCoordinator.shared
        let manager = key.map { shared(accountKey: $0) }
        coordinator.queue.async {
            guard manager?.removed != true, coordinator.activeAccountKey != key else { return }
            coordinator.stopAll()
            coordinator.activeAccountKey = key
            manager?.reconcile()
            coordinator.publishAll()
        }
    }

    public func setAccountActive(_ active: Bool) {
        if active { Self.activateAccount(key: accountKey) }
        else { coordinator.queue.async { if self.coordinator.activeAccountKey == self.accountKey { self.coordinator.stopAll(); self.coordinator.activeAccountKey = nil; self.coordinator.publishAll() } } }
    }

    public func setForegroundActive(_ active: Bool) {
        coordinator.queue.async {
            guard self.coordinator.foreground != active else { return }
            self.coordinator.foreground = active
            if !active {
                self.coordinator.stopAll()
                self.coordinator.flushRunningMarkers()
                self.coordinator.saveIfPending()
            } else {
                for manager in Self.allManagers() { manager.reconcile() }
            }
            self.coordinator.publishAll()
        }
    }

    public func setPowerSaving(_ enabled: Bool) {
        coordinator.queue.async {
            guard self.coordinator.powerSaving != enabled else { return }
            self.coordinator.powerSaving = enabled
            self.coordinator.stopAll()
            if !enabled { for manager in Self.allManagers() { manager.reconcile() } }
            self.coordinator.publishAll()
        }
    }

    public func updateEnvironment(locale: String, appearance: String) {
        coordinator.queue.async {
            let previousLocale = self.environment["locale"]
            let previousAppearance = self.environment["appearance"]
            self.environment["locale"] = .string(String(locale.prefix(64)))
            self.environment["appearance"] = .string(appearance == "dark" ? "dark" : "light")
            if previousLocale != self.environment["locale"] || previousAppearance != self.environment["appearance"] {
                self.invalidateViewModels()
                self.publish()
            }
            if previousLocale != self.environment["locale"] { self.emitNativeEvent(name: "locale.changed", payload: .object(["locale": self.environment["locale"] ?? .string("en")])) }
            if previousAppearance != self.environment["appearance"] { self.emitNativeEvent(name: "theme.changed", payload: .object(["appearance": self.environment["appearance"] ?? .string("light")])) }
        }
    }

    public func emitNativeEvent(name: String, payload: DGPluginJSON, installationId: String? = nil) {
        coordinator.queue.async {
            var eventPayload = payload
            if installationId == nil && (name == "chat.opened" || name == "chat.closed") {
                self.activeChatCount = max(0, self.activeChatCount + (name == "chat.opened" ? 1 : -1))
                if var fields = payload.objectValue {
                    fields["hasActiveChat"] = .bool(self.activeChatCount > 0)
                    eventPayload = .object(fields)
                }
            }
            self.enqueueNativeEvent(name: name, payload: eventPayload, installationId: installationId)
        }
    }

    private func enqueueNativeEvent(name: String, payload: DGPluginJSON, installationId: String?) {
        guard let rule = Self.eventRules[name] else { return }
        var encoded: String?
        for (id, execution) in self.executions where installationId == nil || id == installationId {
            guard execution.subscriptions.contains(name), self.current(id, execution.generation), let record = self.coordinator.state.installations.first(where: { $0.id == id }) else { continue }
            if let capability = rule.0, !self.account(record).grants.contains(where: { $0.capability == capability && (rule.1 == nil || $0.scope == rule.1!) }) { continue }
            if execution.state == .starting && !execution.settingsOnly && (name == "locale.changed" || name == "theme.changed") {
                execution.startupEnvironment[name] = payload
                continue
            }
            guard execution.state == .running else { continue }
            if encoded == nil { encoded = Self.encodeEvent(name: name, payload: payload) }
            guard let event = encoded else { return }
            if Self.stateEvents.contains(name) {
                execution.events.removeAll { $0.0 == name }
            }
            if execution.events.count >= 16 {
                if let index = execution.events.firstIndex(where: { Self.stateEvents.contains($0.0) }) {
                    execution.events.remove(at: index)
                } else if Self.stateEvents.contains(name) {
                    continue
                } else if let pair = execution.events.indices.dropLast().first(where: {
                    execution.events[$0].0 == "chat.opened" && execution.events[$0 + 1].0 == "chat.closed"
                }) {
                    execution.events.removeSubrange(pair...pair + 1)
                } else if let message = execution.events.firstIndex(where: { $0.0 == "message.observed" }) {
                    execution.events.remove(at: message)
                } else if name == "message.observed" {
                    continue
                } else if let other = execution.events.firstIndex(where: { $0.0 != "chat.opened" && $0.0 != "chat.closed" }) {
                    execution.events.remove(at: other)
                } else {
                    execution.events.removeFirst()
                }
            }
            execution.events.append((name, event))
            self.drainEvents(id: id)
        }
    }

    private static func encodeEvent(name: String, payload: DGPluginJSON) -> String? {
        guard (try? payload.validateLimits(maximumDepth: 8, maximumNodes: 1024)) != nil else { return nil }
        if name != "message.observed" {
            guard let data = try? payload.encodedReply(), data.count <= 16384 else { return nil }
        }
        let id = UUID().uuidString.lowercased()
        let timestamp = Date().timeIntervalSince1970
        func encode(_ value: DGPluginJSON) -> String? {
            let event = DGPluginJSON.object(["id": .string(id), "timestamp": .number(timestamp), "version": .number(1), "data": value])
            let envelope = DGPluginJSON.object(["name": .string(name), "payload": event])
            guard let bytes = try? envelope.encodedReply(), bytes.count <= DGPluginJSON.replyByteLimit else { return nil }
            return String(data: bytes, encoding: .utf8)
        }
        if let json = encode(payload) { return json }
        guard name == "message.observed", var fields = payload.objectValue, let text = fields["text"]?.stringValue else { return nil }
        fields["text"] = .string(String(decoding: text.utf16.prefix(8192), as: UTF16.self))
        fields["textTruncated"] = .bool(true)
        return encode(.object(fields))
    }

    private static let stateEvents: Set<String> = ["theme.changed", "locale.changed", "composer.changed"]

    private static let eventRules: [String: (String?, String?)] = [
        "plugin.activated": (nil, nil), "app.foreground": (nil, nil),
        "account.contextChanged": (nil, nil), "theme.changed": ("theme.read", "currentTheme"), "locale.changed": (nil, nil),
        "chat.opened": ("chats.metadata.read", "selectedChats"), "chat.closed": ("chats.metadata.read", "selectedChats"),
        "message.observed": ("messages.read", "selectedChats"),
        "composer.changed": ("composer.read", "activeComposer")
    ]

    private func drainEvents(id: String) {
        if let execution = executions[id], !execution.busy, !execution.uiCallbacks.isEmpty {
            let callback = execution.uiCallbacks.removeFirst()
            deliverUICallback(installationId: id, generation: execution.generation, callback: callback)
            return
        }
        if let execution = executions[id], execution.finishingSettings, !execution.busy {
            stop(id: id)
            coordinator.publishAll()
            return
        }
        guard let execution = executions[id], execution.state == .running, !execution.busy, !execution.events.isEmpty, current(id, execution.generation) else { return }
        if execution.limits.requests >= 600 {
            let delay = execution.limits.windowStart + 60 - ProcessInfo.processInfo.systemUptime
            if delay > 0 {
                if !execution.eventResumeScheduled {
                    execution.eventResumeScheduled = true
                    coordinator.queue.asyncAfter(deadline: .now() + delay) { [weak self, weak execution] in
                        guard let self, let execution, self.current(id, execution.generation) else { return }
                        execution.eventResumeScheduled = false
                        self.drainEvents(id: id)
                    }
                }
                return
            }
        }
        execution.eventQuotaHit = false
        let (name, event) = execution.events.removeFirst()
        guard execution.subscriptions.contains(name) else { drainEvents(id: id); return }
        execution.busy = true
        execution.gestureUntil = 0
        execution.deliveringEvent = true
        execution.runtime?.dispatch(kind: "event", payloadJSON: event) { outcome in
            self.coordinator.queue.async {
                guard self.current(id, execution.generation) else { return }
                execution.busy = false
                execution.deliveringEvent = false
                switch outcome {
                case .success: execution.eventFailures = 0
                case let .failure(error):
                    if error.code == "runtime_busy" {
                        if execution.events.count < 16 { execution.events.insert((name, event), at: 0) }
                        return
                    }
                    if error.code == "plugin_rejected" {
                        // The handler's own error: the runtime keeps running, unless it keeps failing.
                        if !execution.eventQuotaHit || error.detail != "quota_exceeded" {
                            execution.eventFailures += 1
                        }
                        if execution.eventFailures >= 5 { self.fail(id: id, message: "plugin event handlers failed five times in a row"); return }
                    } else {
                        self.fail(id: id, message: "plugin event handler exceeded its budget or stopped")
                        return
                    }
                }
                self.refreshDeferredViewModels(); self.drainEvents(id: id)
            }
        }
    }

    public var installations: [DGPluginInstallation] { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotInstallations }
    public var commands: [DGPluginCommandDescriptor] { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotCommands }
    public var globallyEnabled: Bool { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotEnabled }
    /// True while power saving keeps every plugin stopped; they start again when it turns off.
    public var pausedByPowerSaving: Bool { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotPowerSaving }
    public func iconData(id: String) -> Data? { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotIcons[id] }
    public func canRollback(id: String) -> Bool { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotRollbackIds.contains(id) }
    public var persistenceError: String? { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotPersistenceError }

    /// Read from any thread without waiting for the plugin queue.
    public func viewTransformState(slot: String) -> DGPluginViewTransformState {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        return DGPluginViewTransformState(active: snapshotTransformSlots.contains(slot), revision: snapshotViewRevision &+ (snapshotSlotRevisions[slot] ?? 0))
    }

    // Snapshot reads for the main thread: waiting for the plugin queue could block on a state write or a
    // package verification.
    public var blockedPublishers: [String] {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotBlockedPublishers
    }

    public func publisherIdentity(id: String) -> String? { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotPublishers[id] }

    public func logs(id: String) -> [String] {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return consoleLines[id] ?? []
    }

    public func observeLogs(id: String, callback: @escaping () -> Void) -> UUID {
        let token = UUID()
        snapshotLock.lock()
        consoleObservers[token] = (id, callback)
        snapshotLock.unlock()
        return token
    }

    private func appendLog(id: String, line: String) {
        let entry = Self.logTime.string(from: Date()) + " " + line.components(separatedBy: .newlines).joined(separator: " ")
        snapshotLock.lock()
        consoleLines[id, default: []].append(entry)
        if (consoleLines[id]?.count ?? 0) > 50 { consoleLines[id]?.removeFirst() }
        let watched = consoleObservers.values.contains { $0.0 == id }
        snapshotLock.unlock()
        guard watched, pendingConsoleUpdates.insert(id).inserted else { return }
        coordinator.queue.asyncAfter(deadline: .now() + 0.25) {
            self.pendingConsoleUpdates.remove(id)
            self.snapshotLock.lock()
            let callbacks = self.consoleObservers.values.filter { $0.0 == id }.map { $0.1 }
            self.snapshotLock.unlock()
            DispatchQueue.main.async { callbacks.forEach { $0() } }
        }
    }

    public func diagnostics(id: String) -> [String] { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotDiagnostics[id] ?? [] }

    public func nativeScope(installationId: String) -> String? {
        return coordinator.queue.sync {
            guard let execution = self.executions[installationId], self.current(installationId, execution.generation) else { return nil }
            return execution.generation.uuidString
        }
    }

    public func ownNativeResource(installationId: String, scope: String, cleanup: @escaping () -> Void) -> UUID? {
        return coordinator.queue.sync {
            guard let execution = self.executions[installationId], execution.generation.uuidString == scope, self.current(installationId, execution.generation), execution.nativeCleanup.count < 16 else { return nil }
            let id = UUID(); execution.nativeCleanup[id] = cleanup; return id
        }
    }

    public func releaseNativeResource(installationId: String, token: UUID) {
        coordinator.queue.async { self.executions[installationId]?.nativeCleanup.removeValue(forKey: token) }
    }

    /// Read on every send from the main thread, so it comes from the snapshot.
    public var outgoingTokens: [UUID] { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshotInterceptors }
    public var interceptsOutgoingMessages: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return !snapshotOutgoingReady || !snapshotInterceptors.isEmpty
    }

    private func awaitingInterceptors(_ record: DGPluginStoredRecord) -> Bool {
        guard let limits = rateLimits[record.id],
              coordinator.activeAccountKey == accountKey, coordinator.foreground, !coordinator.powerSaving,
              coordinator.state.globallyEnabled, !record.removing, account(record).enabled,
              account(record).grants.contains(where: { $0.capability == "messages.intercept" && $0.scope == "activeComposer" }) else { return false }
        if let execution = executions[record.id], !execution.settingsOnly { return execution.state == .starting }
        return limits.retryScheduled
    }

    private func outgoingRegistrations() -> [(String, DGPluginExecution, DGPluginRegisteredTransform)] {
        return executions.flatMap { id, execution -> [(String, DGPluginExecution, DGPluginRegisteredTransform)] in
            guard execution.state == .running, current(id, execution.generation),
                  let record = coordinator.state.installations.first(where: { $0.id == id }),
                  account(record).grants.contains(where: { $0.capability == "messages.intercept" && $0.scope == "activeComposer" }) else { return [] }
            return execution.transforms.values.filter { $0.slot == "outgoing" }.map { (id, execution, $0) }
        }.sorted { ($0.2.priority, $0.0, $0.2.id) < ($1.2.priority, $1.0, $1.2.id) }
    }

    public func interceptOutgoingText(_ text: String, completion: @escaping (Result<String?, DGPluginError>) -> Void) {
        self.interceptOutgoingText(text, namingPlugin: { result, _ in completion(result) })
    }

    /// The same as `interceptOutgoingText(_:completion:)`; a failure also gives the name of the plugin that caused it,
    /// or nil when no plugin did.
    public func interceptOutgoingText(_ text: String, namingPlugin completion: @escaping (Result<String?, DGPluginError>, String?) -> Void) {
        let tokens = self.outgoingTokens
        coordinator.queue.async {
            let operation = DGPluginOutgoingOperation()
            let finish: (Result<String?, DGPluginError>) -> Void = { result in
                guard !operation.finished else { return }
                operation.finished = true
                let pluginName: String?
                if case .failure = result, let id = operation.currentInstallation {
                    pluginName = self.coordinator.state.installations.first(where: { $0.id == id })?.manifest.name
                } else {
                    pluginName = nil
                }
                DispatchQueue.main.async {
                    if case .success = result, self.outgoingTokens != tokens {
                        completion(.failure(DGPluginError(code: "cancelled", message: "outgoing plugins changed")), nil)
                    } else { completion(result, pluginName) }
                }
            }
            do {
                if tokens.isEmpty && self.interceptsOutgoingMessages {
                    finish(.failure(DGPluginError(code: "interceptor_starting", message: "outgoing plugins are starting")))
                    return
                }
                if let waiting = self.coordinator.state.installations.first(where: self.awaitingInterceptors) {
                    operation.currentInstallation = waiting.id
                    finish(.failure(DGPluginError(code: "interceptor_starting", message: "outgoing plugin is restarting")))
                    return
                }
                let input = try DGPluginOutgoingMessage.input(text)
                self.coordinator.queue.asyncAfter(deadline: .now() + 3) {
                    guard !operation.finished else { return }
                    if operation.waitingForRuntime {
                        finish(.failure(DGPluginError(code: "busy", message: "outgoing plugin stayed busy; retry sending the draft")))
                    } else {
                        finish(.failure(DGPluginError(code: "timeout", message: "outgoing plugin processing timed out; the draft was kept")))
                    }
                }
                let registrations = self.outgoingRegistrations()
                guard registrations.map({ $0.2.token }) == tokens else {
                    finish(.failure(DGPluginError(code: "cancelled", message: "outgoing plugins changed")))
                    return
                }
                self.applyOutgoingInterceptors(registrations, index: 0, input: input, operation: operation) { result in
                    switch result {
                    case let .success(value):
                        guard registrations.allSatisfy({ id, execution, registration in
                            self.current(id, execution.generation) && execution.transforms[registration.id]?.token == registration.token
                        }) else {
                            finish(.failure(DGPluginError(code: "cancelled", message: "outgoing plugin permission changed")))
                            return
                        }
                        finish(.success(value.objectValue?["cancelled"] == .bool(true) ? nil : value.objectValue?["text"]?.stringValue))
                    case let .failure(error): finish(.failure(error))
                    }
                }
            } catch { finish(.failure(self.pluginError(error))) }
        }
    }

    private func applyOutgoingInterceptors(_ registrations: [(String, DGPluginExecution, DGPluginRegisteredTransform)], index: Int, input: DGPluginJSON, operation: DGPluginOutgoingOperation, completion: @escaping (Result<DGPluginJSON, DGPluginError>) -> Void) {
        guard !operation.finished else { return }
        guard index < registrations.count, input.objectValue?["cancelled"] != .bool(true) else { completion(.success(input)); return }
        let (id, execution, registration) = registrations[index]
        operation.currentInstallation = id
        guard current(id, execution.generation), execution.transforms[registration.id]?.slot == "outgoing" else { completion(.failure(DGPluginError(code: "busy", message: "outgoing plugin is unavailable; retry sending the draft"))); return }
        operation.waitingForRuntime = execution.busy
        guard !execution.busy else {
            // An event, a view transform or a command is running (a command can wait on the network): wait for it.
            // The operation's 3 s timer ends the wait.
            coordinator.queue.asyncAfter(deadline: .now() + 0.02) {
                self.applyOutgoingInterceptors(registrations, index: index, input: input, operation: operation, completion: completion)
            }
            return
        }
        let requestId = UUID().uuidString.lowercased()
        let pending = DGPluginPendingTransform(registrationId: registration.id, slot: "outgoing", input: input)
        execution.pendingTransforms[requestId] = pending
        execution.busy = true
        let payload = DGPluginJSON.object(["id": .string(registration.id), "requestId": .string(requestId), "input": input])
        guard let bytes = try? JSONEncoder().encode(payload), let json = String(data: bytes, encoding: .utf8) else {
            execution.busy = false
            execution.pendingTransforms.removeValue(forKey: requestId)
            completion(.failure(DGPluginError(code: "invalid_argument", message: "outgoing message could not be encoded")))
            return
        }
        let generation = execution.generation
        coordinator.queue.asyncAfter(deadline: .now() + 3) {
            guard self.current(id, generation), self.executions[id]?.pendingTransforms[requestId] != nil else { return }
            self.fail(id: id, message: "outgoing message handler timed out")
        }
        execution.runtime?.dispatch(kind: "transform", payloadJSON: json) { outcome in
            self.coordinator.queue.async {
                execution.busy = false
                execution.pendingTransforms.removeValue(forKey: requestId)
                guard self.current(id, generation) else {
                    if !operation.finished { completion(.failure(DGPluginError(code: "cancelled", message: "outgoing plugin permission changed"))) }
                    return
                }
                if case let .failure(error) = outcome, error.code != "plugin_rejected" && error.code != "runtime_busy" {
                    self.fail(id: id, message: "outgoing message handler exceeded its budget or stopped")
                    if !operation.finished { completion(.failure(DGPluginError(code: "runtime_error", message: "outgoing plugin stopped; the draft was kept"))) }
                    return
                }
                guard !operation.finished, execution.transforms[registration.id]?.token == registration.token else {
                    self.refreshDeferredViewModels()
                    self.drainEvents(id: id)
                    if !operation.finished { completion(.failure(DGPluginError(code: "cancelled", message: "outgoing plugin permission changed"))) }
                    return
                }
                switch outcome {
                case .success where pending.result != nil:
                    registration.failures = 0
                    self.applyOutgoingInterceptors(registrations, index: index + 1, input: pending.result!, operation: operation, completion: completion)
                default:
                    // The handler's own error (or a busy runtime): keep the plugin running and the draft unsent. A handler
                    // that fails three times in a row would block every send, so it stops the plugin.
                    var code = "plugin_error"
                    var runtimeBusy = false
                    if case let .failure(error) = outcome {
                        runtimeBusy = error.code == "runtime_busy"
                        code = runtimeBusy ? "busy" : (error.detail ?? "plugin_error")
                    }
                    if !runtimeBusy && !pending.requestLimitReached {
                        registration.failures += 1
                        if registration.failures >= 3 {
                            self.fail(id: id, message: "outgoing message handlers failed three times in a row")
                            completion(.failure(DGPluginError(code: "runtime_error", message: "outgoing plugin stopped; the draft was kept")))
                            return
                        }
                    }
                    completion(.failure(DGPluginError(code: code, message: "outgoing plugin reported an error; the draft was kept")))
                }
                self.refreshDeferredViewModels()
                self.drainEvents(id: id)
            }
        }
    }

    public func transformedViewModel(slot: String, input: DGPluginJSON, update: @escaping () -> Void) -> DGPluginJSON {
        return resolvedViewModel(slot: slot, input: input, update: update) ?? input
    }

    public func resolvedViewModel(slot: String, input: DGPluginJSON, update: @escaping () -> Void) -> DGPluginJSON? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? DGPluginViewTransform.validatedData(slot: slot, input: input, encoder: encoder) else { return input }
        let key = slot + ":" + DGPluginInstaller.digest(encoded)
        snapshotLock.lock(); let cached = viewModelCache[key]; snapshotLock.unlock()
        if let cached { return cached }
        coordinator.queue.async {
            if self.pendingViewModels[key] != nil {
                self.pendingViewModels[key]?.append(update)
                return
            }
            if self.deferredViewUpdates[key] != nil {
                self.deferredViewUpdates[key]?.append(update)
                return
            }
            guard self.hasViewCapacity else {
                if self.viewRetries.count < 64 {
                    self.viewRetries.append(update)
                } else {
                    self.needsViewRefresh = true
                }
                return
            }
            self.pendingViewModels[key] = [update]
            let revision = DGPluginViewRevision(self.revision(for: slot))
            let registrations = self.executions.flatMap { id, execution -> [(String, DGPluginExecution, DGPluginRegisteredTransform)] in
                guard execution.state == .running, self.current(id, execution.generation), let record = self.coordinator.state.installations.first(where: { $0.id == id }), record.manifest.profile == "localPrivate", self.account(record).grants.contains(where: { $0.capability == "ui.transform" && $0.scope == slot }) else { return [] }
                return execution.transforms.values.filter { $0.slot == slot }.map { (id, execution, $0) }
            }.sorted { lhs, rhs in
                if lhs.2.priority != rhs.2.priority { return lhs.2.priority < rhs.2.priority }
                return (lhs.0, lhs.2.id) < (rhs.0, rhs.2.id)
            }
            self.applyViewTransforms(registrations, index: 0, slot: slot, input: input, revision: revision) { result, deferred in
                let updates = self.pendingViewModels.removeValue(forKey: key) ?? []
                defer { self.retryWaitingViews() }
                guard revision.value == self.revision(for: slot) else {
                    DispatchQueue.main.async { updates.forEach { $0() } }
                    return
                }
                if deferred {
                    self.deferredViewUpdates[key] = updates
                    return
                }
                self.snapshotLock.lock()
                if self.viewModelCache.count >= 32 { self.viewModelCache.removeAll() }
                self.viewModelCache[key] = result
                self.snapshotLock.unlock()
                if result != input || (slot == "chatList" && !registrations.isEmpty) { DispatchQueue.main.async { updates.forEach { $0() } } }
            }
        }
        return nil
    }

    private func applyViewTransforms(_ registrations: [(String, DGPluginExecution, DGPluginRegisteredTransform)], index: Int, slot: String, input: DGPluginJSON, revision: DGPluginViewRevision, completion: @escaping (DGPluginJSON, Bool) -> Void) {
        guard revision.value == self.revision(for: slot), index < registrations.count else { completion(input, false); return }
        let (id, execution, registration) = registrations[index]
        guard current(id, execution.generation), execution.transforms[registration.id] != nil else { applyViewTransforms(registrations, index: index + 1, slot: slot, input: input, revision: revision, completion: completion); return }
        guard !execution.busy else { completion(input, true); return }
        let requestId = UUID().uuidString.lowercased()
        let pending = DGPluginPendingTransform(registrationId: registration.id, slot: slot, input: input)
        pending.viewRevision = revision
        execution.pendingTransforms[requestId] = pending
        execution.busy = true
        let payload = DGPluginJSON.object(["id": .string(registration.id), "requestId": .string(requestId), "input": input])
        guard let bytes = try? JSONEncoder().encode(payload), let json = String(data: bytes, encoding: .utf8) else { execution.busy = false; execution.pendingTransforms.removeValue(forKey: requestId); completion(input, false); return }
        execution.runtime?.dispatch(kind: "transform", payloadJSON: json) { outcome in
            self.coordinator.queue.async {
                execution.busy = false
                execution.pendingTransforms.removeValue(forKey: requestId)
                guard self.current(id, execution.generation) else { completion(input, false); return }
                if case let .failure(error) = outcome, error.code != "plugin_rejected" && error.code != "runtime_busy" {
                    self.fail(id: id, message: "plugin view-model transform exceeded its budget or stopped")
                    completion(input, false)
                    return
                }
                guard revision.value == self.revision(for: slot), execution.transforms[registration.id]?.token == registration.token else {
                    completion(input, false)
                    if self.current(id, execution.generation) { self.refreshDeferredViewModels(); self.drainEvents(id: id) }
                    return
                }
                let output: DGPluginJSON
                if case .success = outcome, let result = pending.result {
                    registration.failures = 0; output = result
                } else if pending.requestLimitReached {
                    output = input
                    if !execution.refreshAfterQuota {
                        execution.refreshAfterQuota = true
                        let delay = max(0, execution.limits.windowStart + 60 - ProcessInfo.processInfo.systemUptime)
                        self.coordinator.queue.asyncAfter(deadline: .now() + delay) {
                            guard self.current(id, execution.generation) else { return }
                            execution.refreshAfterQuota = false
                            self.invalidateViewModels()
                            self.publish()
                        }
                    }
                } else if case let .failure(error) = outcome, error.code == "runtime_busy" {
                    completion(input, true)
                    return
                } else {
                    // A rejected handler or a missing result keeps the native order; three in a row stop the plugin.
                    registration.failures += 1; output = input
                    if registration.failures >= 3 { self.fail(id: id, message: "plugin view-model transforms repeatedly failed") }
                }
                self.refreshDeferredViewModels()
                self.applyViewTransforms(registrations, index: index + 1, slot: slot, input: output, revision: revision, completion: completion)
                self.drainEvents(id: id)
            }
        }
    }

    private func revision(for slot: String) -> UInt64 {
        return viewModelRevision &+ (slotRevisions[slot] ?? 0)
    }

    private func invalidateStorageViews(_ execution: DGPluginExecution) {
        let registered = Set(execution.transforms.values.map { $0.slot }).subtracting(["outgoing"])
        guard !registered.isEmpty else { return }
        var changed = false
        for slot in registered {
            let active = execution.pendingTransforms.values.first { $0.slot == slot }?.viewRevision
            let prefix = slot + ":"
            snapshotLock.lock()
            let count = viewModelCache.count
            viewModelCache = viewModelCache.filter { !$0.key.hasPrefix(prefix) }
            let evicted = count != viewModelCache.count
            snapshotLock.unlock()
            if active != nil && !evicted && pendingViewModels.keys.filter({ $0.hasPrefix(prefix) }).count <= 1 { continue }
            let previous = revision(for: slot)
            slotRevisions[slot, default: 0] &+= 1
            if active?.value == previous { active?.value = revision(for: slot) }
            changed = true
        }
        if changed { publish() }
    }

    private func invalidateViewModels() {
        viewModelRevision &+= 1
        snapshotLock.lock(); viewModelCache.removeAll(); snapshotLock.unlock()
        refreshDeferredViewModels()
    }

    private var hasViewCapacity: Bool {
        return pendingViewModels.count < 8 && pendingViewModels.count + deferredViewUpdates.count < 16
    }

    private func retryWaitingViews() {
        guard hasViewCapacity else { return }
        if !viewRetries.isEmpty {
            let callbacks = viewRetries
            viewRetries.removeAll()
            DispatchQueue.main.async { callbacks.forEach { $0() } }
        }
        if needsViewRefresh {
            needsViewRefresh = false
            viewRefreshRevision &+= 1
            publish()
        }
    }

    private func refreshDeferredViewModels() {
        defer { retryWaitingViews() }
        let callbacks = deferredViewUpdates.values.flatMap { $0 }; deferredViewUpdates.removeAll()
        if !callbacks.isEmpty { DispatchQueue.main.async { callbacks.forEach { $0() } } }
    }

    @discardableResult public func observe(_ callback: @escaping () -> Void) -> UUID {
        let id = UUID()
        snapshotLock.lock(); observers[id] = callback; snapshotLock.unlock()
        DispatchQueue.main.async(execute: callback)
        return id
    }

    public func removeObserver(_ id: UUID) {
        snapshotLock.lock()
        observers.removeValue(forKey: id)
        consoleObservers.removeValue(forKey: id)
        snapshotLock.unlock()
    }

    private func account(_ record: DGPluginStoredRecord) -> DGPluginAccountRecord {
        return record.accounts[accountKey] ?? DGPluginAccountRecord(settings: DGPluginPolicy.settingsDefaults(record.manifest))
    }

    fileprivate func publish() {
        guard !removed else { return }
        var icons: [String: Data] = [:]
        let values = coordinator.state.installations.map { record -> DGPluginInstallation in
            let account = self.account(record)
            let state: DGPluginState
            if record.removing { state = .removing }
            else if account.failures >= 3 { state = .quarantined }
            else if let execution = executions[record.id], !execution.settingsOnly { state = execution.state }
            else if !requiredGranted(record, account) && (account.enabled || account.needsUpdateConsent == true) { state = .permissionRequired }
            else if account.lastError != nil { state = .failed }
            else if awaitingInterceptors(record) { state = .starting }
            else { state = .installedDisabled }
            icons[record.id] = coordinator.icon(record)
            let trust = (coordinator.state.revokedPublishers ?? []).contains(record.publisherIdentity) ? "revoked" : record.trust
            let local = trust == "revoked" ? [] : self.settingsPermissions(record)
            return DGPluginInstallation(id: record.id, manifest: record.manifest, digest: record.digest, trust: trust, enabled: account.enabled, state: state, grants: account.grants, settingsGrants: local, settings: account.settings, lastError: account.lastError ?? coordinator.startupError?.message)
        }
        let commands = executions.values.filter { $0.state == .running }.flatMap { $0.commands }.sorted { ($0.installationId, $0.id) < ($1.installationId, $1.id) }
        var transformSlots = Set<String>()
        for (id, execution) in executions where execution.state == .running && current(id, execution.generation) {
            guard let record = coordinator.state.installations.first(where: { $0.id == id }), record.manifest.profile == "localPrivate" else { continue }
            let grants = account(record).grants
            for transform in execution.transforms.values where transform.slot != "outgoing" && grants.contains(where: { $0.capability == "ui.transform" && $0.scope == transform.slot }) {
                transformSlots.insert(transform.slot)
            }
        }
        var intercepts = outgoingRegistrations().map { $0.2.token }
        for record in coordinator.state.installations where awaitingInterceptors(record) {
            if let token = rateLimits[record.id]?.pendingInterceptor { intercepts.append(token) }
        }
        let publishers = Dictionary(coordinator.state.installations.map { ($0.id, $0.publisherIdentity) }, uniquingKeysWith: { first, _ in first })
        rateLimits = rateLimits.filter { publishers[$0.key] != nil }
        let diagnostics = Dictionary(coordinator.state.installations.map { ($0.id, self.account($0).diagnostics ?? []) }, uniquingKeysWith: { first, _ in first })
        snapshotLock.lock()
        if coordinator.activeAccountKey != accountKey {
            consoleLines.removeAll()
        } else {
            for id in consoleLines.keys where publishers[id] == nil {
                consoleLines.removeValue(forKey: id)
            }
        }
        snapshotTransformSlots = transformSlots; snapshotViewRevision = viewModelRevision &+ viewRefreshRevision
        snapshotSlotRevisions = slotRevisions
        snapshotBlockedPublishers = coordinator.state.revokedPublishers ?? []
        snapshotOutgoingReady = !coordinator.state.globallyEnabled || coordinator.powerSaving || !values.contains { item in
            item.enabled && item.state != .running && item.state != .removing && item.grants.contains { $0.capability == "messages.intercept" && $0.scope == "activeComposer" }
        }
        snapshotInterceptors = intercepts; snapshotPublishers = publishers; snapshotDiagnostics = diagnostics
        snapshotInstallations = values; snapshotCommands = commands; snapshotIcons = icons; snapshotEnabled = coordinator.state.globallyEnabled; snapshotPowerSaving = coordinator.powerSaving
        snapshotRollbackIds = Set(coordinator.state.installations.filter { $0.previous != nil && !$0.removing }.map { $0.id })
        snapshotPersistenceError = coordinator.startupError?.message ?? coordinator.persistenceError ?? coordinator.deferredSaveError
        let callbacks = Array(observers.values)
        snapshotLock.unlock()
        DispatchQueue.main.async { for callback in callbacks { callback() } }
    }

    private func requiredGranted(_ record: DGPluginStoredRecord, _ account: DGPluginAccountRecord) -> Bool {
        let keys = Set(account.grants.map(DGPluginPolicy.permissionKey))
        return record.manifest.permissions.allSatisfy { keys.contains(DGPluginPolicy.permissionKey($0)) }
    }

    public func updateError(_ package: DGVerifiedPluginPackage) -> DGPluginError? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        if snapshotBlockedPublishers.contains(package.publisherIdentity) {
            return DGPluginError(code: "source_revoked", message: "this publisher key has been revoked on this device")
        }
        guard let existing = snapshotInstallations.first(where: { $0.manifest.id == package.manifest.id }) else { return nil }
        if existing.trust == "revoked" && snapshotPublishers[existing.id] == package.publisherIdentity {
            return DGPluginError(code: "source_revoked", message: "this publisher key has been revoked on this device")
        }
        return updateError(package, manifest: existing.manifest, removing: existing.state == .removing, trust: existing.trust, publisher: snapshotPublishers[existing.id])
    }

    private func updateError(_ package: DGVerifiedPluginPackage, manifest: DGPluginManifest, removing: Bool, trust: String, publisher: String?) -> DGPluginError? {
        guard !removing else { return DGPluginError(code: "conflict", message: "finish removing the previous installation first") }
        guard manifest.profile == package.manifest.profile else { return DGPluginError(code: "permission_denied", message: "changing execution profile requires removing the old installation and its data") }
        guard self.version(package.manifest.version, isNewerThan: manifest.version) else { return DGPluginError(code: "conflict", message: "only a newer reviewed version can replace this installation") }
        guard trust == "signatureVerified", package.trust == "signatureVerified" else {
            return DGPluginError(code: "publisher_unverified", message: "in-place updates require both versions to be signed; remove the old installation first")
        }
        guard publisher == package.publisherIdentity else { return DGPluginError(code: "publisher_changed", message: "remove the old installation before changing publisher") }
        return nil
    }

    public func install(_ preview: DGVerifiedPluginPackage, review: DGPluginInstallReview? = nil, completion: @escaping (Result<String, DGPluginError>) -> Void) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                let package = try DGPluginInstaller.preview(data: preview.originalData, fileName: preview.fileName)
                guard package.digest == preview.digest else { throw DGPluginError(code: "integrity_error", message: "package changed since preview") }
                try DGPluginPolicy.validateProfile(package.manifest)
                guard !(self.coordinator.state.revokedPublishers ?? []).contains(package.publisherIdentity) else { throw DGPluginError(code: "source_revoked", message: "this publisher key has been revoked on this device") }
                let previousState = self.coordinator.state
                var record: DGPluginStoredRecord
                let installed = self.coordinator.state.installations.first(where: { $0.manifest.id == package.manifest.id })
                if let review {
                    let grants = installed.map { Set(self.account($0).grants.map(DGPluginPolicy.permissionKey)) } ?? []
                    guard review.id == installed?.id, review.digest == installed?.digest, review.grants == grants else {
                        throw DGPluginError(code: "revision_conflict", message: "installation changed after review")
                    }
                }
                if let existing = installed {
                    if let error = self.updateError(package, manifest: existing.manifest, removing: existing.removing, trust: existing.trust, publisher: existing.publisherIdentity) {
                        throw error
                    }
                    self.coordinator.stopAll(id: existing.id)
                    record = existing
                    record.previous = DGPluginPreviousVersion(manifest: existing.manifest, digest: existing.digest, publisherIdentity: existing.publisherIdentity, trust: existing.trust, fileName: existing.fileName, accounts: existing.accounts)
                    record.updateUnconfirmed = true
                    let allowed = Set((package.manifest.permissions + package.manifest.optionalPermissions).map(DGPluginPolicy.permissionKey))
                    for key in record.accounts.keys {
                        guard var account = record.accounts[key] else { continue }
                        account.grants.removeAll { !allowed.contains(DGPluginPolicy.permissionKey($0)) }
                        let granted = Set(account.grants.map(DGPluginPolicy.permissionKey))
                        let missing = package.manifest.permissions.contains { !granted.contains(DGPluginPolicy.permissionKey($0)) }
                        let preserve = key != self.accountKey || !self.coordinator.state.globallyEnabled
                        account.needsUpdateConsent = preserve && missing && (account.enabled || account.needsUpdateConsent == true) ? true : nil
                        account.enabled = preserve && account.enabled && !missing
                        account.lastError = nil
                        account.failures = 0
                        account.settings = try DGPluginPolicy.migratedSettings(account.settings, manifest: package.manifest)
                        record.accounts[key] = account
                    }
                    record.manifest = package.manifest; record.digest = package.digest; record.trust = package.trust; record.fileName = package.fileName
                } else {
                    guard self.coordinator.state.installations.count < 32 else { throw DGPluginError(code: "quota_exceeded", message: "installation limit reached") }
                    record = DGPluginStoredRecord(id: UUID().uuidString.lowercased(), manifest: package.manifest, digest: package.digest, publisherIdentity: package.publisherIdentity, trust: package.trust, fileName: package.fileName)
                    record.accounts[self.accountKey] = DGPluginAccountRecord(settings: DGPluginPolicy.settingsDefaults(package.manifest))
                }
                let destination = self.coordinator.packageURL(record)
                let directory = destination.deletingLastPathComponent()
                let files = FileManager.default
                let directoryExisted = files.fileExists(atPath: directory.path)
                let archiveExisted = files.fileExists(atPath: destination.path)
                do {
                    try self.coordinator.testFailure("packageWrite")
                    try files.createDirectory(at: directory, withIntermediateDirectories: true)
                    try package.originalData.write(to: destination, options: .atomic)
                    self.coordinator.state.installations.removeAll { $0.id == record.id }
                    self.coordinator.state.installations.append(record)
                    try self.coordinator.persist()
                } catch {
                    self.coordinator.state = previousState
                    // An update uses the same directory as the versions already in the registry.
                    if !directoryExisted {
                        try? files.removeItem(at: directory)
                    } else if !archiveExisted {
                        try? files.removeItem(at: destination)
                    }
                    throw error
                }
                self.coordinator.cacheIcon(package)
                try? self.coordinator.pruneVersions(record)
                if installed != nil {
                    for manager in Self.allManagers() where manager !== self { manager.reconcile() }
                }
                self.coordinator.publishAll()
                let installationId = record.id
                DispatchQueue.main.async { completion(.success(installationId)) }
            } catch {
                for manager in Self.allManagers() { manager.reconcile() }
                self.coordinator.publishAll()
                self.complete(completion, error: error)
            }
        }
    }

    private func version(_ value: String, isNewerThan previous: String) -> Bool {
        guard let left = DGPluginSemanticVersion(value), let right = DGPluginSemanticVersion(previous) else { return false }
        return left > right
    }

    public func setEnabled(id: String, enabled: Bool, reviewedDigest: String? = nil, approved: [DGPluginPermission] = [], completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                guard let index = self.coordinator.state.installations.firstIndex(where: { $0.id == id && !$0.removing }) else { throw DGPluginError(code: "stale_handle", message: "installation is no longer available") }
                let record = self.coordinator.state.installations[index]
                var account = self.account(record)
                if enabled {
                    guard !(self.coordinator.state.revokedPublishers ?? []).contains(record.publisherIdentity) else { throw DGPluginError(code: "source_revoked", message: "this publisher key has been revoked on this device") }
                }
                if let reviewedDigest {
                    guard record.digest == reviewedDigest else { throw DGPluginError(code: "revision_conflict", message: "plugin changed after review") }
                    if enabled {
                        guard self.coordinator.state.globallyEnabled else { throw DGPluginError(code: "plugin_disabled", message: "plugins are paused") }
                        let declared = Set((record.manifest.permissions + record.manifest.optionalPermissions).map(DGPluginPolicy.permissionKey))
                        let retained = account.grants.filter { declared.contains(DGPluginPolicy.permissionKey($0)) }
                        let keys = Set(retained.map(DGPluginPolicy.permissionKey))
                        let missing = record.manifest.permissions.filter { !keys.contains(DGPluginPolicy.permissionKey($0)) }
                        guard Set(missing.map(DGPluginPolicy.permissionKey)) == Set(approved.map(DGPluginPolicy.permissionKey)) else {
                            throw DGPluginError(code: "revision_conflict", message: "required permissions changed after review")
                        }
                        account.grants = retained + missing
                        account.deniedSettingsPermissions?.subtract(account.grants.map(DGPluginPolicy.permissionKey))
                    }
                }
                if enabled {
                    guard self.requiredGranted(record, account) else { throw DGPluginError(code: "permission_denied", message: "grant required permissions before enabling this plugin") }
                    try DGPluginPolicy.validateProfile(record.manifest)
                    if account.failures >= 3 { account.failures = 0 }
                    account.lastError = nil
                }
                account.enabled = enabled
                account.needsUpdateConsent = nil
                if !enabled { self.stop(id: id) }
                self.coordinator.state.installations[index].accounts[self.accountKey] = account
                do { try self.coordinator.persist() } catch {
                    if enabled { self.coordinator.state.installations[index] = record } else { self.coordinator.scheduleSave() }
                    self.coordinator.publishAll()
                    throw DGPluginError(code: "storage_error", message: "unable to save plugin state; execution has stopped")
                }
                if !enabled { self.stop(id: id); self.coordinator.publishAll(); DispatchQueue.main.async { completion(.success(())) } }
                else { self.start(id: id, completion: completion) }
            } catch { self.complete(completion, error: error) }
        }
    }

    public func exportPackage(id: String, completion: @escaping (Result<(data: Data, fileName: String), DGPluginError>) -> Void) {
        coordinator.queue.async {
            do {
                guard let record = self.coordinator.state.installations.first(where: { $0.id == id && !$0.removing }) else { throw DGPluginError(code: "stale_handle", message: "installation is no longer available") }
                let package = try self.coordinator.package(record)
                let name = record.manifest.id.split(separator: ".").last.map(String.init) ?? "plugin"
                let fileName = name + (record.fileName.lowercased().hasSuffix(".donut.js") ? ".donut.js" : ".dgplugin")
                DispatchQueue.main.async { completion(.success((package.originalData, fileName))) }
            } catch { self.complete(completion, error: error) }
        }
    }

    public func setGloballyEnabled(_ enabled: Bool) {
        coordinator.queue.async {
            guard !self.removed else { return }
            let previous = self.coordinator.state.globallyEnabled
            self.coordinator.state.globallyEnabled = enabled
            if !enabled { self.coordinator.stopAll() }
            do { try self.coordinator.persist(); self.coordinator.persistenceError = nil } catch {
                if enabled { self.coordinator.state.globallyEnabled = previous } else { self.coordinator.scheduleSave() }
                self.coordinator.persistenceError = "unable to save the global switch; execution remains stopped for this session"
                self.coordinator.publishAll()
                return
            }
            for manager in Self.allManagers() { manager.reconcile() }
            self.coordinator.publishAll()
        }
    }

    public func setGrants(id: String, permissions: [DGPluginPermission], completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        updateGrants(id: id, completion: completion) { _, _ in permissions }
    }

    public func setGrant(id: String, permission: DGPluginPermission, granted: Bool, reviewedDigest: String, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        updateGrants(id: id, revoking: granted ? nil : permission, completion: completion) { record, current in
            guard record.digest == reviewedDigest else { throw DGPluginError(code: "revision_conflict", message: "plugin package changed; review permissions again") }
            let identity = DGPluginPolicy.permissionKey(permission)
            var updated = current.filter { DGPluginPolicy.permissionKey($0) != identity }
            if granted { updated.append(permission) }
            return updated
        }
    }

    private func updateGrants(id: String, revoking: DGPluginPermission? = nil, completion: @escaping (Result<Void, DGPluginError>) -> Void, update: @escaping (DGPluginStoredRecord, [DGPluginPermission]) throws -> [DGPluginPermission]) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                guard let index = self.coordinator.state.installations.firstIndex(where: { $0.id == id && !$0.removing }) else { throw DGPluginError(code: "stale_handle", message: "installation is unavailable") }
                let record = self.coordinator.state.installations[index]
                var account = self.account(record)
                guard !(self.coordinator.state.revokedPublishers ?? []).contains(record.publisherIdentity) else { throw DGPluginError(code: "source_revoked", message: "this publisher key has been revoked on this device") }
                let permissions = try update(record, account.grants)
                let declared = Set((record.manifest.permissions + record.manifest.optionalPermissions).map(DGPluginPolicy.permissionKey))
                guard permissions.allSatisfy({ declared.contains(DGPluginPolicy.permissionKey($0)) }) else { throw DGPluginError(code: "permission_denied", message: "permission was not declared by this package") }
                let previous = Set(account.grants.map(DGPluginPolicy.permissionKey))
                let local = Set(self.settingsPermissions(record).map(DGPluginPolicy.permissionKey))
                let requested = Set(permissions.map(DGPluginPolicy.permissionKey))
                var revoked = previous.subtracting(requested)
                if let revoking { revoked.insert(DGPluginPolicy.permissionKey(revoking)) }
                let denied = (account.deniedSettingsPermissions ?? []).union(revoked.intersection(local)).subtracting(requested)
                account.deniedSettingsPermissions = denied.isEmpty ? nil : denied
                account.grants = permissions
                account.lastError = nil
                // The runtime stops either way: it must not keep work that a revoked permission allowed, and a new grant
                // takes effect from activate(). A plugin that still holds every required permission keeps its switch and
                // starts again; one that lost a required permission cannot run and turns off.
                let restart = account.enabled && self.requiredGranted(record, account)
                if !restart { account.enabled = false }
                self.coordinator.state.installations[index].accounts[self.accountKey] = account
                do { try self.coordinator.persist() } catch {
                    self.coordinator.state.installations[index] = record
                    if !revoked.isEmpty {
                        self.stop(id: id)
                        var safe = self.account(record)
                        safe.enabled = false
                        safe.grants.removeAll { revoked.contains(DGPluginPolicy.permissionKey($0)) }
                        safe.deniedSettingsPermissions = (safe.deniedSettingsPermissions ?? []).union(revoked.intersection(local))
                        self.coordinator.state.installations[index].accounts[self.accountKey] = safe
                        self.coordinator.stateBytes = nil
                        self.coordinator.scheduleSave()
                    }
                    self.coordinator.publishAll()
                    throw DGPluginError(code: "storage_error", message: "unable to save plugin state; changes may not survive restart")
                }
                self.stop(id: id)
                if restart { self.start(id: id, completion: completion) }
                else { self.coordinator.publishAll(); DispatchQueue.main.async { completion(.success(())) } }
            } catch { self.complete(completion, error: error) }
        }
    }

    public func updateSettings(id: String, values: [String: DGPluginJSON], completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        mutate(id: id, stop: false, completion: completion) { record, account in
            try DGPluginPolicy.validateSettings(values, manifest: record.manifest)
            account.settings = values
        }
    }

    public func updateSetting(id: String, key: String, value: DGPluginJSON, reviewedDigest: String, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        mutate(id: id, stop: false, completion: completion) { record, account in
            guard record.digest == reviewedDigest else { throw DGPluginError(code: "revision_conflict", message: "plugin package changed; reopen settings") }
            var values = account.settings
            values[key] = value
            try DGPluginPolicy.validateSettings(values, manifest: record.manifest)
            account.settings = values
        }
    }

    public func resetData(id: String, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        mutate(id: id, clearPrevious: true, completion: completion) { record, account in
            account.storage = [:]; account.needsUpdateConsent = nil; account.settings = DGPluginPolicy.settingsDefaults(record.manifest); account.enabled = false; account.diagnostics = nil
            account.lastError = nil
            account.failures = 0
        }
    }

    public func rollback(id: String, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        coordinator.queue.async {
            do { try self.requireAccount(); try self.restorePrevious(id: id); self.coordinator.publishAll(); DispatchQueue.main.async { completion(.success(())) } }
            catch { self.complete(completion, error: error) }
        }
    }

    private func restorePrevious(id: String) throws {
        guard let index = coordinator.state.installations.firstIndex(where: { $0.id == id && !$0.removing }), let previous = coordinator.state.installations[index].previous else { throw DGPluginError(code: "feature_unavailable", message: "no previous installed version is available") }
        let current = coordinator.state.installations[index]
        guard previous.publisherIdentity == current.publisherIdentity, previous.manifest.profile == current.manifest.profile, !(coordinator.state.revokedPublishers ?? []).contains(previous.publisherIdentity) else { throw DGPluginError(code: "permission_denied", message: "previous version is not eligible for rollback") }
        var restored = current
        restored.manifest = previous.manifest; restored.digest = previous.digest; restored.publisherIdentity = previous.publisherIdentity; restored.trust = previous.trust; restored.fileName = previous.fileName; restored.previous = nil; restored.updateUnconfirmed = nil
        restored.accounts = previous.accounts
        for key in restored.accounts.keys {
            let retained = Set((current.accounts[key]?.grants ?? []).map(DGPluginPolicy.permissionKey))
            restored.accounts[key]?.deniedSettingsPermissions = current.accounts[key]?.deniedSettingsPermissions
            restored.accounts[key]?.enabled = false
            restored.accounts[key]?.grants.removeAll { !retained.contains(DGPluginPolicy.permissionKey($0)) }
            restored.accounts[key]?.lastError = nil
        }
        for (key, account) in current.accounts where restored.accounts[key] == nil {
            if let denied = account.deniedSettingsPermissions, !denied.isEmpty {
                restored.accounts[key] = DGPluginAccountRecord(deniedSettingsPermissions: denied, settings: DGPluginPolicy.settingsDefaults(restored.manifest))
            }
        }
        _ = try coordinator.package(restored)
        coordinator.state.installations[index] = restored
        do { try coordinator.persist() } catch { coordinator.state.installations[index] = current; throw error }
        coordinator.stopAll(id: id)
        try? coordinator.pruneVersions(restored)
    }

    public func setPublisherRevoked(_ identity: String, revoked: Bool, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                guard identity.hasPrefix("ed25519:"), identity.count == 72, identity.dropFirst(8).allSatisfy({ $0.isHexDigit }) else { throw DGPluginError(code: "invalid_argument", message: "invalid publisher fingerprint") }
                let previous = self.coordinator.state.revokedPublishers
                var identities = Set(previous ?? [])
                if revoked { identities.insert(identity) } else { identities.remove(identity) }
                guard identities.count <= 256 else { throw DGPluginError(code: "quota_exceeded", message: "publisher revocation limit reached") }
                self.coordinator.state.revokedPublishers = identities.sorted()
                if revoked {
                    for index in self.coordinator.state.installations.indices where self.coordinator.state.installations[index].publisherIdentity == identity {
                        let id = self.coordinator.state.installations[index].id
                        self.coordinator.stopAll(id: id)
                        for key in self.coordinator.state.installations[index].accounts.keys {
                            self.coordinator.state.installations[index].accounts[key]?.enabled = false
                            self.coordinator.state.installations[index].accounts[key]?.grants = []
                        }
                    }
                }
                do { try self.coordinator.persist() } catch {
                    if !revoked { self.coordinator.state.revokedPublishers = previous } else { self.coordinator.scheduleSave() }
                    self.coordinator.publishAll()
                    throw DGPluginError(code: "storage_error", message: "publisher trust could not be saved")
                }
                self.coordinator.publishAll()
                DispatchQueue.main.async { completion(.success(())) }
            } catch { self.complete(completion, error: error) }
        }
    }

    private func mutate(id: String, stop: Bool = true, clearPrevious: Bool = false, completion: @escaping (Result<Void, DGPluginError>) -> Void, action: @escaping (DGPluginStoredRecord, inout DGPluginAccountRecord) throws -> Void) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                guard let index = self.coordinator.state.installations.firstIndex(where: { $0.id == id && !$0.removing }) else { throw DGPluginError(code: "stale_handle", message: "installation is unavailable") }
                let record = self.coordinator.state.installations[index]
                var account = self.account(record)
                try action(record, &account)
                if stop { self.stop(id: id) }
                self.coordinator.state.installations[index].accounts[self.accountKey] = account
                if !stop && account.settings != self.account(record).settings {
                    self.coordinator.state.installations[index].updateUnconfirmed = nil
                }
                if clearPrevious, var previous = record.previous {
                    previous.accounts.removeValue(forKey: self.accountKey)
                    self.coordinator.state.installations[index].previous = previous.accounts.isEmpty ? nil : previous
                    if previous.accounts.isEmpty { self.coordinator.state.installations[index].updateUnconfirmed = nil }
                }
                do { try self.coordinator.persist() } catch {
                    if !stop { self.coordinator.state.installations[index] = record } else { self.coordinator.scheduleSave() }
                    self.coordinator.publishAll()
                    throw DGPluginError(code: "storage_error", message: "unable to save plugin state; changes may not survive restart")
                }
                if clearPrevious {
                    self.snapshotLock.lock()
                    self.consoleLines.removeValue(forKey: id)
                    self.snapshotLock.unlock()
                    try? self.coordinator.pruneVersions(self.coordinator.state.installations[index])
                }
                if !stop { self.invalidateViewModels() }
                self.coordinator.publishAll()
                DispatchQueue.main.async { completion(.success(())) }
            } catch { self.complete(completion, error: error) }
        }
    }

    public func remove(id: String, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        coordinator.queue.async {
            do {
                try self.requireAccount()
                guard let index = self.coordinator.state.installations.firstIndex(where: { $0.id == id }) else { throw DGPluginError(code: "stale_handle", message: "installation is already removed") }
                self.coordinator.state.installations[index].removing = true
                do { try self.coordinator.persist() } catch {
                    self.coordinator.stopAll(id: id)
                    throw DGPluginError(code: "storage_error", message: "execution stopped; removal could not be saved and needs retry")
                }
                self.coordinator.stopAll(id: id)
                self.coordinator.publishAll()
                try self.coordinator.cleanupFiles(self.coordinator.state.installations[index])
                self.coordinator.state.installations.remove(at: index)
                try self.coordinator.persist()
                self.coordinator.publishAll()
                DispatchQueue.main.async { completion(.success(())) }
            } catch { self.coordinator.publishAll(); self.complete(completion, error: error) }
        }
    }

    fileprivate func stop(id: String) {
        guard let execution = executions.removeValue(forKey: id) else { return }
        execution.pageTokens = [:]
        let removed = Set(execution.transforms.values.map { $0.token })
        snapshotLock.lock()
        if snapshotInterceptors.contains(where: { removed.contains($0) }) {
            snapshotOutgoingReady = false
            snapshotInterceptors.removeAll { removed.contains($0) }
        }
        snapshotLock.unlock()
        coordinator.clearRunning(DGPluginRunningMarker(account: accountKey, installation: id))
        invalidateViewModels()
        execution.assetFiles.removeAll()
        execution.assetHandles.removeAll()
        execution.state = .stopping
        execution.commands.removeAll(); execution.contributions.removeAll(); execution.subscriptions.removeAll()
        execution.runtime?.stop()
        let cleanup = execution.cleanup + Array(execution.pageCleanup.values) + Array(execution.nativeCleanup.values)
        execution.nativeCleanup = [:]
        for cancel in execution.networkRequests.values { cancel() }
        execution.networkRequests = [:]
        execution.cleanup = []
        execution.pageCleanup = [:]; execution.assets = [:]
        DispatchQueue.main.async { cleanup.forEach { $0() } }
    }

    fileprivate func stopAll() { for id in Array(executions.keys) { stop(id: id) } }

    fileprivate func reconcile() {
        guard !removed, coordinator.activeAccountKey == accountKey else { return }
        for record in coordinator.state.installations where !record.removing {
            let account = self.account(record)
            if coordinator.state.globallyEnabled && account.enabled && account.failures < 3 && account.lastError == nil && (executions[record.id] == nil || executions[record.id]?.settingsOnly == true) { start(id: record.id, completion: { _ in }) }
        }
        for (id, owners) in settingsOwners where !owners.isEmpty && executions[id] == nil && coordinator.state.installations.contains(where: { $0.id == id && !$0.removing }) {
            start(id: id, settings: true, completion: { _ in })
        }
    }

    private func current(_ id: String, _ generation: UUID) -> Bool {
        guard coordinator.startupError == nil, coordinator.foreground, !coordinator.powerSaving, coordinator.activeAccountKey == accountKey, let execution = executions[id], execution.generation == generation, let record = coordinator.state.installations.first(where: { $0.id == id && !$0.removing }), !(coordinator.state.revokedPublishers ?? []).contains(record.publisherIdentity) else { return false }
        return execution.settingsOnly ? (execution.finishingSettings || !(settingsOwners[id] ?? []).isEmpty) : coordinator.state.globallyEnabled && account(record).enabled
    }

    public func prepareSettings(id: String, owner: UUID, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        coordinator.queue.async {
            guard let record = self.coordinator.state.installations.first(where: { $0.id == id && !$0.removing }) else { self.complete(completion, error: DGPluginError(code: "stale_handle", message: "installation is unavailable")); return }
            guard self.settingsPermissions(record).contains(where: { $0.capability == "ui.contribute" }) else { DispatchQueue.main.async { completion(.success(())) }; return }
            // The screen is registered even while the plugin runs normally: if that execution stops, the screen still
            // needs a settings session at the next reconcile.
            self.settingsOwners[id, default: []].insert(owner)
            if let execution = self.executions[id], self.current(id, execution.generation) {
                execution.finishingSettings = false
                DispatchQueue.main.async { completion(.success(())) }
                return
            }
            self.start(id: id, settings: true, completion: completion)
        }
    }

    public func closeSettings(id: String, owner: UUID) {
        coordinator.queue.async {
            _ = self.settingsOwners[id]?.remove(owner)
            guard self.settingsOwners[id]?.isEmpty ?? true else { return }
            self.settingsOwners.removeValue(forKey: id)
            guard let execution = self.executions[id], execution.settingsOnly else { return }
            if execution.activeUIEdit != nil || execution.uiCallbacks.contains(where: { $0.isEdit }) {
                execution.finishingSettings = true
                execution.gestureUntil = 0
                execution.uiCallbacks.removeAll { !$0.isEdit }
                return
            }
            self.stop(id: id)
            self.coordinator.publishAll()
        }
    }

    private func deferActivation(id: String, limits: DGPluginRateLimits, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        if !limits.retryScheduled {
            limits.retryScheduled = true
            let delay = max(0, limits.windowStart + 60 - ProcessInfo.processInfo.systemUptime)
            coordinator.queue.asyncAfter(deadline: .now() + delay) { [weak self, weak limits] in
                guard let self, let limits, self.rateLimits[id] === limits else { return }
                limits.retryScheduled = false
                guard self.executions[id] == nil else { return }
                self.reconcile()
            }
        }
        coordinator.publishAll()
        DispatchQueue.main.async { completion(.success(())) }
    }

    private func start(id: String, settings: Bool = false, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        do {
            guard let record = coordinator.state.installations.first(where: { $0.id == id && !$0.removing }) else { throw DGPluginError(code: "stale_handle", message: "installation is unavailable") }
            stop(id: id)
            guard coordinator.startupError == nil, !(coordinator.state.revokedPublishers ?? []).contains(record.publisherIdentity) else { throw DGPluginError(code: "permission_denied", message: "plugin execution is unavailable") }
            guard coordinator.activeAccountKey == accountKey, coordinator.foreground, !coordinator.powerSaving, settings || coordinator.state.globallyEnabled else {
                coordinator.publishAll(); DispatchQueue.main.async { completion(.success(())) }; return
            }
            guard settings || requiredGranted(record, account(record)) else { throw DGPluginError(code: "permission_denied", message: "required permissions were revoked") }
            if settings {
                guard settingsPermissions(record).contains(where: { $0.capability == "ui.contribute" }) else { throw DGPluginError(code: "permission_denied", message: "settings access was revoked") }
                guard executions.values.filter({ $0.settingsOnly }).count < 2 else { throw DGPluginError(code: "quota_exceeded", message: "at most two plugin settings screens may be open at once") }
            }
            let limits = rateLimits[id] ?? DGPluginRateLimits()
            rateLimits[id] = limits
            limits.refresh(at: ProcessInfo.processInfo.systemUptime)
            let previousRequests = limits.requests
            if previousRequests >= 600 {
                deferActivation(id: id, limits: limits, completion: completion)
                return
            }
            let package = try coordinator.package(record)
            let execution = DGPluginExecution(limits: limits)
            execution.settingsOnly = settings
            if !execution.settingsOnly { try coordinator.markRunning(DGPluginRunningMarker(account: accountKey, installation: id)) }
            execution.assetFiles = package.files.filter { $0.key.hasPrefix("assets/") }
            executions[id] = execution
            let grants = settings ? settingsPermissions(record) : account(record).grants
            let runtimeEnvironment = pluginEnvironment(grants: grants, settingsOnly: settings)
            let environmentJSON = String(data: try JSONEncoder().encode(DGPluginJSON.object(runtimeEnvironment)), encoding: .utf8) ?? "{}"
            let runtime = try DGPluginRuntime(files: package.files.filter { $0.key.hasSuffix(".js") }, entry: package.manifest.entry, environmentJSON: environmentJSON, log: { [weak self, weak execution] line in
                guard let self, let execution else { return }
                self.coordinator.queue.async {
                    guard self.executions[id] === execution else { return }
                    self.appendLog(id: id, line: line)
                }
            }, request: { [weak self, weak execution] request, reply in
                guard let self = self, let execution = execution else { reply("{\"error\":{\"code\":\"plugin_disabled\",\"message\":\"plugin stopped\"}}"); return }
                self.coordinator.queue.async { self.handle(request, installationId: id, generation: execution.generation, reply: reply) }
            })
            execution.runtime = runtime
            runtime.start { [weak self, weak execution] result in
                guard let self = self, let execution = execution else {
                    DispatchQueue.main.async { completion(.failure(DGPluginError(code: "cancelled", message: "activation was cancelled"))) }
                    return
                }
                self.coordinator.queue.async {
                    guard self.current(id, execution.generation) else { DispatchQueue.main.async { completion(.failure(DGPluginError(code: "cancelled", message: "activation was cancelled"))) }; return }
                    switch result {
                    case .success:
                        execution.state = .running
                        execution.busy = false
                        self.invalidateViewModels()
                        if !execution.settingsOnly {
                            self.enqueueNativeEvent(name: "plugin.activated", payload: .object([:]), installationId: id)
                            self.enqueueNativeEvent(name: "account.contextChanged", payload: .object(["active": .bool(true)]), installationId: id)
                            self.enqueueNativeEvent(name: "app.foreground", payload: .object(["active": .bool(true)]), installationId: id)
                            for name in ["locale.changed", "theme.changed"] {
                                if let payload = execution.startupEnvironment.removeValue(forKey: name) {
                                    self.enqueueNativeEvent(name: name, payload: payload, installationId: id)
                                }
                            }
                            if self.activeChatCount > 0 {
                                self.enqueueNativeEvent(name: "chat.opened", payload: .object(["hasActiveChat": .bool(true)]), installationId: id)
                            }
                        }
                        self.drainEvents(id: id)
                        // The updated version has started once: a later failed activation no longer rolls it back.
                        if !execution.settingsOnly, let index = self.coordinator.state.installations.firstIndex(where: { $0.id == id }), self.coordinator.state.installations[index].updateUnconfirmed == true {
                            self.coordinator.state.installations[index].updateUnconfirmed = nil
                            do { try self.coordinator.persist() }
                            catch { self.coordinator.scheduleSave() }
                        }
                        self.coordinator.publishAll()
                        // Ten seconds cover activate() and the events delivered right after it; a crash later is not
                        // taken for this plugin's, so its marker goes.
                        let generation = execution.generation
                        self.coordinator.queue.asyncAfter(deadline: .now() + 10) {
                            guard self.executions[id]?.generation == generation else { return }
                            self.coordinator.clearRunning(DGPluginRunningMarker(account: self.accountKey, installation: id))
                        }
                        DispatchQueue.main.async { completion(.success(())) }
                    case let .failure(error):
                        if previousRequests > 0 && execution.eventQuotaHit && limits.requests >= 600 {
                            self.stop(id: id)
                            self.deferActivation(id: id, limits: limits, completion: completion)
                            return
                        }
                        let reason: String
                        switch error.code {
                        case "execution_timeout", "native_wait_timeout": reason = "plugin startup timed out"
                        case "memory_limit": reason = "plugin startup memory limit"
                        case "cpu_budget_exceeded", "native_work_limit", "microtask_limit": reason = "plugin startup work limit"
                        case "javascript_error", "promise_rejected": reason = "plugin startup script error"
                        case "unresolved_promise": reason = "plugin startup incomplete"
                        default: reason = "plugin activation failed"
                        }
                        self.fail(id: id, message: reason)
                        DispatchQueue.main.async { completion(.failure(DGPluginError(code: "runtime_error", message: reason))) }
                    }
                }
            }
            coordinator.publishAll()
        } catch {
            if settings { stop(id: id); coordinator.publishAll() }
            else { fail(id: id, message: "plugin could not start") }
            complete(completion, error: error)
        }
    }

    private func fail(id: String, message: String) {
        if executions[id]?.settingsOnly == true { stop(id: id); coordinator.publishAll(); return }
        let activationFailed = executions[id]?.state == .starting
        stop(id: id)
        if activationFailed, let record = coordinator.state.installations.first(where: { $0.id == id }), record.previous != nil, record.updateUnconfirmed == true { try? restorePrevious(id: id) }
        if let index = coordinator.state.installations.firstIndex(where: { $0.id == id }) {
            var account = self.account(coordinator.state.installations[index])
            account.failures += 1; account.lastError = message; account.enabled = false
            let entry = ISO8601DateFormatter().string(from: Date()) + " " + message
            account.diagnostics = Array(((account.diagnostics ?? []) + [entry]).suffix(20))
            coordinator.state.installations[index].accounts[accountKey] = account
            do { try coordinator.persist() } catch { coordinator.scheduleSave() }
        }
        coordinator.publishAll()
    }

    public func runCommand(installationId: String, commandId: String, registrationId: UUID? = nil, input: DGPluginJSON = .null, chatRequest: DGPluginNativeRequest? = nil, commandCurrent: (() -> Bool)? = nil, completion: @escaping (Result<Void, DGPluginError>) -> Void) {
        let renderer = nativeRender
        coordinator.queue.async {
            guard let execution = self.executions[installationId], execution.state == .running, !execution.busy, self.current(installationId, execution.generation), commandCurrent?() != false, execution.commands.contains(where: { $0.id == commandId && (registrationId == nil || $0.registrationId == registrationId) }) else { self.complete(completion, error: DGPluginError(code: "plugin_disabled", message: "command is no longer available or is already running")); return }
            execution.busy = true
            execution.commandEpoch = UUID()
            execution.chatCommandRequest = chatRequest
            execution.commandRenderer = renderer
            execution.commandCurrent = commandCurrent
            execution.gestureUntil = ProcessInfo.processInfo.systemUptime + 5
            let epoch = execution.commandEpoch
            do {
                let payload = DGPluginJSON.object(["id": .string(commandId), "input": input])
                let json = String(data: try JSONEncoder().encode(payload), encoding: .utf8) ?? "{}"
                execution.runtime?.dispatch(kind: "command", payloadJSON: json) { result in
                    self.coordinator.queue.async {
                        guard self.current(installationId, execution.generation), execution.commandEpoch == epoch else { self.complete(completion, error: DGPluginError(code: "cancelled", message: "command was cancelled")); return }
                        execution.gestureUntil = 0
                        execution.chatCommandRequest = nil
                        execution.commandRenderer = nil
                        execution.commandCurrent = nil
                        execution.busy = false
                        self.refreshDeferredViewModels()
                        self.drainEvents(id: installationId)
                        switch result {
                        case .success: DispatchQueue.main.async { completion(.success(())) }
                        case let .failure(error):
                            if error.code == "runtime_busy" { self.complete(completion, error: DGPluginError(code: "busy", message: "a plugin callback is still running; retry the command")) }
                            else if error.code == "plugin_rejected" {
                                // The command's own error (often a native refusal it did not catch): report it, keep the plugin on.
                                self.complete(completion, error: DGPluginError(code: error.detail ?? "plugin_error", message: "the plugin command reported an error"))
                            }
                            else { self.fail(id: installationId, message: "plugin command exceeded its budget or stopped"); self.complete(completion, error: DGPluginError(code: "runtime_error", message: "command failed")) }
                        }
                    }
                }
            } catch { execution.busy = false; execution.gestureUntil = 0; execution.chatCommandRequest = nil; execution.commandRenderer = nil; execution.commandCurrent = nil; self.complete(completion, error: error) }
        }
    }

    private static func validateStorageKeys(_ data: Data) throws {
        guard data.contains(where: { $0 >= 128 || $0 == 92 }) else { return }
        var objects: [Set<String>] = []
        var index = data.startIndex
        while index < data.endIndex {
            let start = index
            index += 1
            switch data[start] {
            case 123: objects.append([])
            case 125: _ = objects.popLast()
            case 34:
                while index < data.endIndex && data[index] != 34 {
                    index += data[index] == 92 ? 2 : 1
                }
                guard index < data.endIndex else { throw DGPluginError(code: "invalid_argument", message: "invalid JSON string") }
                index += 1
                let end = index
                while index < data.endIndex && [9, 10, 13, 32].contains(data[index]) { index += 1 }
                if index < data.endIndex, data[index] == 58, !objects.isEmpty {
                    let key = try JSONDecoder().decode(String.self, from: data[start..<end])
                    guard objects[objects.count - 1].insert(key).inserted else {
                        throw DGPluginError(code: "invalid_argument", message: "duplicate or canonically equivalent object keys")
                    }
                }
            default: break
            }
        }
    }

    private func handle(_ request: String, installationId: String, generation: UUID, reply: @escaping (String) -> Void) {
        do {
            guard request.utf8.count <= 262144, let data = request.data(using: .utf8) else { throw DGPluginError(code: "feature_unavailable", message: "unknown plugin method") }
            let decoded: DGPluginJSON
            do { decoded = try JSONDecoder().decode(DGPluginJSON.self, from: data) } catch { throw DGPluginError(code: "invalid_argument", message: "plugin request is not valid JSON text; a string cut inside an emoji is one cause") }
            guard case let .object(envelope) = decoded, let method = envelope["method"]?.dgString, let rule = DGPluginPolicy.methods[method] else { throw DGPluginError(code: "feature_unavailable", message: "unknown plugin method") }
            let params = envelope["params"] ?? .object([:])
            guard case .object = params else { throw DGPluginError(code: "invalid_argument", message: "method parameters must be an object") }
            guard current(installationId, generation), let execution = executions[installationId], let index = coordinator.state.installations.firstIndex(where: { $0.id == installationId }) else { throw DGPluginError(code: "plugin_disabled", message: "plugin execution is no longer current") }
            let now = ProcessInfo.processInfo.systemUptime
            execution.limits.refresh(at: now)
            let pending = (params.dgObject?["requestId"]?.dgString).flatMap { execution.pendingTransforms[$0] }
            let isReply = pending.map { $0.result == nil && method == ($0.slot == "outgoing" ? "messages.interceptor.result" : "ui.transform.result") } ?? false
            if !isReply {
                guard execution.limits.requests < 600 else {
                    execution.eventQuotaHit = true
                    for transform in execution.pendingTransforms.values { transform.requestLimitReached = true }
                    throw DGPluginError(code: "quota_exceeded", message: "plugin request budget exceeded")
                }
                execution.limits.requests += 1
            }
            let record = coordinator.state.installations[index]
            let account = self.account(record)
            if execution.finishingSettings || execution.editingClosedPage {
                if method == "ui.render" || method == "ui.dispose" || method == "ui.toast" {
                    respond(.success(method == "ui.render" ? params.dgObject?["id"] ?? .null : .null), reply)
                    return
                }
                guard Self.settingsMethods.contains(method), !method.hasPrefix("ui.") else {
                    throw DGPluginError(code: "cancelled", message: "plugin page closed")
                }
            }
            if execution.settingsOnly {
                if ["ui.transform.register", "messages.interceptor.register"].contains(method) {
                    respond(.success(.string(params.dgObject?["id"]?.dgString ?? "settings-inactive")), reply); return
                }
                if ["ui.transform.unregister", "messages.interceptor.unregister", "events.subscribe", "events.unsubscribe"].contains(method) { respond(.success(.null), reply); return }
                if method == "ui.command.register", params.dgObject?["placement"]?.dgString != "settings" {
                    respond(.success(.string(params.dgObject?["id"]?.dgString ?? "settings-inactive")), reply); return
                }
                guard Self.settingsMethods.contains(method) else { throw DGPluginError(code: "plugin_disabled", message: "only local plugin settings are available while the plugin is disabled") }
            }
            try authorize(rule, record: record, account: account, execution: execution)
            guard rule.available else { throw DGPluginError(code: "feature_unavailable", message: "this adapter is not available in this client") }
            if method == "messages.send", execution.chatCommandRequest == nil {
                throw DGPluginError(code: "scope_denied", message: "run a plugin command from the recipient chat to send")
            }
            if ["messages.send", "messages.edit", "messages.delete"].contains(method) {
                // Bound the effects of any single command or sequence of commands, whatever the adapter answers.
                execution.limits.messageActionTimes.removeAll { now - $0 >= 60 }
                guard execution.limits.messageActionTimes.count < 20, execution.limits.messageActionTimes.filter({ now - $0 < 10 }).count < 5 else {
                    throw DGPluginError(code: "rate_limited", message: "plugins may send, edit or delete at most five messages in ten seconds and twenty a minute")
                }
                execution.limits.messageActionTimes.append(now)
            } else if method == "ui.toast" {
                guard let values = params.dgObject, Set(values.keys) == ["text"], let text = values["text"]?.dgString, !text.isEmpty, text.utf16.count <= 512 else {
                    throw DGPluginError(code: "invalid_argument", message: "invalid plugin notice")
                }
                execution.limits.noticeTimes.removeAll { now - $0 >= 10 }
                if (execution.state == .starting || execution.deliveringEvent) && (nativeRequest == nil || execution.limits.noticeTimes.count >= 5) {
                    respond(.success(.null), reply)
                    return
                }
                guard execution.limits.noticeTimes.count < 5 else { throw DGPluginError(code: "rate_limited", message: "plugins may show at most five notices in ten seconds") }
                execution.limits.noticeTimes.append(now)
            }
            if method == "storage.set" || method == "settings.set" { try Self.validateStorageKeys(data) }
            if let result = try local(method: method, params: params, index: index, execution: execution) { respond(.success(result), reply); return }
            let epoch = execution.commandEpoch
            let waitsForUser = ["messages.sendInteractive", "messages.compose", "translation.request", "files.pick", "notifications.local"].contains(method)
            let validity = { [weak self] () -> Bool in
                guard let self = self else { return false }
                return self.coordinator.queue.sync { self.current(installationId, generation) && (!rule.requiresGesture || (self.executions[installationId]?.commandEpoch == epoch && (waitsForUser || ProcessInfo.processInfo.systemUptime <= (self.executions[installationId]?.gestureUntil ?? 0)))) }
            }
            if method == "network.request" {
                guard record.manifest.profile == "publicNetwork", execution.networkRequests.count < 4, execution.limits.networkCount < 30 else { throw DGPluginError(code: "quota_exceeded", message: "public request quota exceeded") }
                let origins = account.grants.filter { $0.capability == "network.public" && $0.scope == "declaredOrigins" }.flatMap { $0.origins }
                let token = UUID()
                execution.limits.networkCount += 1
                let cancel = DGPluginPublicNetwork.request(params: params, allowedOrigins: origins, validity: validity) { result in
                    self.coordinator.queue.async {
                        execution.networkRequests.removeValue(forKey: token)
                        guard self.current(installationId, generation) else { self.respond(.failure(DGPluginError(code: "cancelled", message: "public request cancelled")), reply); return }
                        self.respond(result, reply)
                    }
                }
                execution.networkRequests[token] = cancel
                return
            }
            if method == "ui.render" {
                guard case let .object(page) = params, let pageId = page["id"]?.dgString, !pageId.isEmpty, pageId.utf8.count <= 64, !execution.pagesPending.contains(pageId), execution.contributions.isEmpty || execution.contributions[pageId] != nil else { throw DGPluginError(code: "feature_unavailable", message: "one plugin page may be open at a time") }
                let previousToken = execution.pageTokens[pageId]
                let pageToken = previousToken ?? UUID()
                let origin = execution.pageContexts[pageToken] ?? execution.callbackContext
                let commandCurrent = origin?.current ?? execution.commandCurrent
                guard let renderer = origin?.render ?? (execution.chatCommandRequest == nil ? execution.commandRenderer ?? nativeRender : execution.commandRenderer) else {
                    throw DGPluginError(code: "feature_unavailable", message: "no page renderer is attached")
                }
                let editingPage = execution.activeUIEdit?.pageToken == pageToken
                execution.pageTokens[pageId] = pageToken
                execution.pagesPending.insert(pageId)
                execution.contributions[pageId] = .null
                let pluginName = record.manifest.name
                var renderedPage = page
                renderedPage["__dgThemeTokens"] = execution.themeTokens
                renderedPage["__dgInputTime"] = .number(execution.lastUIEvent.flatMap { $0.page == pageToken ? $0.time : nil } ?? 0)
                let nativePage = DGPluginJSON.object(renderedPage)
                let reportCallbackError = origin == nil ? self.nativeCallbackError : origin?.report
                if let commandCurrent {
                    execution.pageContexts[pageToken] = origin ?? DGPluginExecution.PageContext(current: commandCurrent, request: execution.chatCommandRequest, render: renderer, report: reportCallbackError)
                }
                let pageCurrent = { [weak execution] in
                    commandCurrent?() != false && execution?.pageIsCurrent(pageId, token: pageToken) == true
                }
                let assets = execution.assets
                let assetProvider = { (handle: String) -> Data? in
                    return pageCurrent() ? assets[handle] : nil
                }
                let closed = { [weak self] in
                    guard let self = self else { return }
                    self.coordinator.queue.async {
                        guard self.current(installationId, generation), execution.pageTokens[pageId] == pageToken else { return }
                        if execution.pagesPending.contains(pageId) {
                            if execution.activeUIEdit?.pageToken != pageToken {
                                execution.pagesClosedDuringRender.insert(pageId)
                                return
                            }
                            execution.pagesPending.remove(pageId)
                        }
                        execution.pageTokens.removeValue(forKey: pageId)
                        execution.pageCleanup.removeValue(forKey: pageId)
                        execution.contributions.removeValue(forKey: pageId)
                    }
                }
                DispatchQueue.main.async { [self] in
                    let result: Result<() -> Void, DGPluginError>
                    if pageCurrent() {
                        result = renderer(installationId, nativePage, pluginName, pageCurrent, assetProvider, { [weak self] nodeId, value in
                            self?.dispatchUICallback(installationId: installationId, generation: generation, pageId: pageId, pageToken: pageToken, page: nativePage, nodeId: nodeId, value: value, onError: { error in reportCallbackError?(installationId, pageId, error) })
                        }, closed)
                    } else {
                        result = .failure(DGPluginError(code: "cancelled", message: "page cancelled"))
                    }
                    self.coordinator.queue.async {
                        guard self.current(installationId, generation), execution.pageTokens[pageId] == pageToken else {
                            if case let .success(cleanup) = result { DispatchQueue.main.async { cleanup() } }
                            if editingPage && self.current(installationId, generation) {
                                self.respond(.success(.string(pageId)), reply)
                            } else {
                                self.respond(.failure(DGPluginError(code: "cancelled", message: "page cancelled")), reply)
                            }
                            return
                        }
                        execution.pagesPending.remove(pageId)
                        // A page shown now is a new one (the closed page was no longer there to update) and keeps the token.
                        let replacedPageClosed = execution.pagesClosedDuringRender.remove(pageId) != nil
                        switch result {
                        case let .success(cleanup):
                            execution.pageCleanup[pageId] = cleanup
                            execution.contributions[pageId] = .null
                            self.respond(.success(.string(pageId)), reply)
                        case let .failure(error):
                            if let previousToken, !replacedPageClosed { execution.pageTokens[pageId] = previousToken }
                            else { execution.pageTokens.removeValue(forKey: pageId); execution.pageCleanup.removeValue(forKey: pageId); execution.contributions.removeValue(forKey: pageId) }
                            self.respond(.failure(error), reply)
                        }
                    }
                }
                return
            }
            let optionalNotice = method == "ui.toast" && (execution.state == .starting || execution.deliveringEvent)
            let pageContext = execution.callbackContext
            guard let adapter = (pageContext == nil ? execution.chatCommandRequest ?? nativeRequest : pageContext?.request) else {
                if optionalNotice { respond(.success(.null), reply); return }
                throw DGPluginError(code: "feature_unavailable", message: "no native adapter is attached to this screen")
            }
            DispatchQueue.main.async {
                guard pageContext?.current() != false, validity() else { self.respond(.failure(DGPluginError(code: "cancelled", message: "native operation cancelled")), reply); return }
                adapter(installationId, method, params, validity) { result in
                    self.coordinator.queue.async {
                        guard self.current(installationId, generation) else { self.respond(.failure(DGPluginError(code: "cancelled", message: "permission or account context changed")), reply); return }
                        do {
                            guard let currentRecord = self.coordinator.state.installations.first(where: { $0.id == installationId }) else { throw DGPluginError(code: "stale_handle", message: "installation removed") }
                            guard !rule.requiresGesture || execution.commandEpoch == epoch else { throw DGPluginError(code: "cancelled", message: "native action no longer belongs to this gesture") }
                            try self.authorize(rule, record: currentRecord, account: self.account(currentRecord), execution: execution, allowNativeWait: waitsForUser || method == "messages.send")
                            if method == "ui.toast", case let .failure(error) = result,
                               (execution.editingClosedPage && error.code == "cancelled") || (optionalNotice && ["cancelled", "feature_unavailable", "rate_limited"].contains(error.code)) {
                                self.respond(.success(.null), reply)
                            } else {
                                self.respond(result, reply)
                            }
                        } catch { self.respond(.failure(self.pluginError(error)), reply) }
                    }
                }
            }
        } catch { respond(.failure(pluginError(error)), reply) }
    }

    private static let settingsMethods: Set<String> = ["environment.get", "settings.get", "settings.set", "capabilities.has", "capabilities.list", "storage.get", "storage.set", "storage.remove", "storage.keys", "ui.command.register", "ui.command.unregister", "ui.render", "ui.dispose", "ui.toast", "assets.image", "theme.get", "theme.contribute", "theme.clear"]

    private func settingsPermissions(_ record: DGPluginStoredRecord) -> [DGPluginPermission] {
        let account = self.account(record)
        let granted = Set(account.grants.map(DGPluginPolicy.permissionKey))
        let optional = record.manifest.optionalPermissions.filter { granted.contains(DGPluginPolicy.permissionKey($0)) }
        let required = record.manifest.permissions.filter { account.deniedSettingsPermissions?.contains(DGPluginPolicy.permissionKey($0)) != true }
        return (required + optional).filter {
            ($0.capability == "ui.contribute" && ["settings", "supportedSlots"].contains($0.scope)) || ($0.capability == "storage.local" && $0.scope == "pluginAccount") || ($0.capability == "theme.read" && $0.scope == "currentTheme") || ($0.capability == "theme.contribute" && $0.scope == "localTokens")
        }
    }

    private func authorize(_ rule: DGPluginMethodRule, record: DGPluginStoredRecord, account: DGPluginAccountRecord, execution: DGPluginExecution, allowNativeWait: Bool = false) throws {
        try DGPluginPolicy.validateProfile(record.manifest)
        if rule.capability != nil {
            let declared = Set((record.manifest.permissions + record.manifest.optionalPermissions).map(DGPluginPolicy.permissionKey))
            let grants = execution.settingsOnly ? settingsPermissions(record) : account.grants
            guard grants.contains(where: { rule.matches($0) && declared.contains(DGPluginPolicy.permissionKey($0)) }) else {
                throw DGPluginError(code: "permission_denied", message: "required capability or scope was not granted")
            }
        }
        if rule.requiresGesture && !allowNativeWait && ProcessInfo.processInfo.systemUptime > execution.gestureUntil { throw DGPluginError(code: "permission_denied", message: "this operation requires a current native user action") }
    }

    private func pluginEnvironment(grants: [DGPluginPermission], settingsOnly: Bool) -> [String: DGPluginJSON] {
        var result = environment
        if !grants.contains(where: { $0.capability == "theme.read" && $0.scope == "currentTheme" }) {
            result.removeValue(forKey: "appearance")
        }
        result["lowPowerMode"] = .bool(coordinator.powerSaving)
        result["executionMode"] = .string(settingsOnly ? "settings" : "normal")
        return result
    }

    private func local(method: String, params: DGPluginJSON, index: Int, execution: DGPluginExecution) throws -> DGPluginJSON? {
        let arguments = params.dgObject ?? [:]
        let record = coordinator.state.installations[index]
        var account = self.account(record)
        let grants = execution.settingsOnly ? settingsPermissions(record) : account.grants
        var stateDelta = 0
        var updatedStorageBytes: Int?
        switch method {
        case "environment.get":
            return .object(pluginEnvironment(grants: grants, settingsOnly: execution.settingsOnly))
        case "settings.get": return .object(DGPluginPolicy.settingsDefaults(record.manifest).merging(account.settings) { _, value in value })
        case "settings.set":
            guard let patch = arguments["values"]?.dgObject else { throw DGPluginError(code: "invalid_argument", message: "expected settings values") }
            var values = DGPluginPolicy.settingsDefaults(record.manifest)
            values.merge(account.settings) { _, value in value }
            values.merge(patch) { _, value in value }
            try DGPluginPolicy.validateSettings(values, manifest: record.manifest)
            if record.accounts[accountKey] != nil && account.settings == values { return .null }
            if execution.pendingTransforms.values.contains(where: { $0.slot != "outgoing" }) {
                let now = ProcessInfo.processInfo.systemUptime
                if let last = execution.lastTransformSettingsWrite, now - last < 1 {
                    throw DGPluginError(code: "rate_limited", message: "repeated settings change during view update")
                }
                execution.lastTransformSettingsWrite = now
            }
            stateDelta = try JSONEncoder().encode(values).count - JSONEncoder().encode(account.settings).count
            account.settings = values
        case "capabilities.has":
            guard let name = arguments["capability"]?.dgString else { throw DGPluginError(code: "invalid_argument", message: "expected capability") }
            return .bool(grants.contains { $0.capability == name && (name != "ui.transform" || ["profile", "chatList"].contains($0.scope)) } && DGPluginPolicy.methods.values.contains { $0.capability == name && $0.available })
        case "capabilities.list":
            let now = ProcessInfo.processInfo.systemUptime
            let canNotify = (execution.chatCommandRequest ?? nativeRequest) != nil && execution.limits.noticeTimes.filter { now - $0 < 10 }.count < 5
            return .object(Dictionary(uniqueKeysWithValues: DGPluginPolicy.methods.map { name, rule in
                (name, .bool((name != "ui.toast" || canNotify) && rule.available && (!execution.settingsOnly || Self.settingsMethods.contains(name)) && (rule.capability == nil || grants.contains { rule.matches($0) && (rule.capability != "ui.transform" || ["profile", "chatList"].contains($0.scope)) })))
            }))
        case "storage.keys":
            let after = arguments["after"]?.dgString
            guard arguments["after"] == nil || (after.map { !$0.isEmpty && $0.utf8.count <= 128 } ?? false) else {
                throw DGPluginError(code: "invalid_argument", message: "invalid storage cursor")
            }
            // Even when every byte of a 128-byte key takes six JSON bytes, 64 keys fit in one reply.
            let pageSize = 64
            let keys = account.storage.keys.sorted().drop(while: { key in after.map { key <= $0 } ?? false })
            let page = keys.prefix(pageSize)
            let next = keys.count > pageSize ? page.last : nil
            return .object(["keys": .array(page.map(DGPluginJSON.string)), "next": next.map(DGPluginJSON.string) ?? .null])
        case "storage.get", "storage.set", "storage.remove":
            guard let key = arguments["key"]?.dgString, !key.isEmpty, key.utf8.count <= 128, !["__proto__", "prototype", "constructor"].contains(key) else { throw DGPluginError(code: "invalid_argument", message: "invalid storage key") }
            if let index = account.storage.index(forKey: key), !account.storage[index].key.utf8.elementsEqual(key.utf8) {
                throw DGPluginError(code: "invalid_argument", message: "storage key conflicts with an existing Unicode spelling")
            }
            if method == "storage.get" { return account.storage[key] ?? .null }
            // The quota is kept as a running estimate per execution, so a write no longer encodes the whole storage.
            var bytes = try execution.storageBytes ?? account.storage.reduce(0) { $0 + (try Self.storageEntryBytes(key: $1.key, value: $1.value)) }
            let previousBytes = bytes
            if let old = account.storage[key] { bytes -= try Self.storageEntryBytes(key: key, value: old) }
            if method == "storage.remove" { account.storage.removeValue(forKey: key) }
            else {
                guard let value = arguments["value"], account.storage.count < 1024 || account.storage[key] != nil else {
                    throw DGPluginError(code: "quota_exceeded", message: "storage item exceeds its quota")
                }
                try value.validateLimits()
                guard try DGPluginPolicy.replyFits(value) else {
                    throw DGPluginError(code: "quota_exceeded", message: "storage item is too large to read back")
                }
                bytes += try Self.storageEntryBytes(key: key, value: value)
                guard bytes <= 5 * 1024 * 1024 else { throw DGPluginError(code: "quota_exceeded", message: "plugin storage quota exceeded") }
                account.storage[key] = value
            }
            stateDelta = bytes - previousBytes
            if account.storage.isEmpty != self.account(record).storage.isEmpty { stateDelta += account.storage.isEmpty ? 1 : -1 }
            updatedStorageBytes = bytes
        case "ui.command.register":
            guard let id = arguments["id"]?.dgString, id.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\\z", options: .regularExpression) != nil, let title = arguments["title"]?.dgString, !title.isEmpty, title.utf16.count <= 100, let placement = arguments["placement"]?.dgString, ["composer", "selection", "messageMenu", "chatToolbar", "settings"].contains(placement), execution.commands.count < 64 || execution.commands.contains(where: { $0.id == id }) else { throw DGPluginError(code: "invalid_argument", message: "invalid command descriptor") }
            guard grants.contains(where: { $0.capability == "ui.contribute" && ($0.scope == placement || $0.scope == "supportedSlots") }) else { throw DGPluginError(code: "scope_denied", message: "command placement was not granted") }
            execution.commands.removeAll { $0.id == id }
            execution.commands.append(DGPluginCommandDescriptor(installationId: record.id, id: id, title: title, placement: placement))
            if execution.state == .running { publish() }
            return .string(id)
        case "ui.command.unregister":
            guard let id = arguments["id"]?.dgString else { throw DGPluginError(code: "invalid_argument", message: "expected command id") }
            execution.commands.removeAll { $0.id == id }
            if execution.state == .running { publish() }
            return .null
        case "ui.transform.register", "messages.interceptor.register":
            let outgoing = method == "messages.interceptor.register"
            let allowedSlots = outgoing ? ["outgoing"] : ["profile", "chatList", "displayLinks"]
            let transformCapability = outgoing ? "messages.intercept" : "ui.transform"
            guard Set(arguments.keys).isSubset(of: ["id", "slot", "priority"]), let id = arguments["id"]?.dgString, id.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\\z", options: .regularExpression) != nil, let slot = arguments["slot"]?.dgString, allowedSlots.contains(slot), account.grants.contains(where: { $0.capability == transformCapability && $0.scope == (outgoing ? "activeComposer" : slot) }), execution.transforms.count < 8 || execution.transforms[id] != nil else { throw DGPluginError(code: "scope_denied", message: "invalid or ungranted local transform slot") }
            guard slot != "displayLinks" else { throw DGPluginError(code: "feature_unavailable", message: "displayed-link transforms have no native screen adapter in this client") }
            let priority = arguments["priority"]?.dgNumber ?? 0
            guard priority.isFinite, priority.rounded() == priority, abs(priority) <= 100, arguments["priority"] == nil || arguments["priority"]?.dgNumber != nil else { throw DGPluginError(code: "invalid_argument", message: "invalid transform priority") }
            execution.transforms[id] = DGPluginRegisteredTransform(id: id, slot: slot, priority: Int(priority))
            if execution.state == .running {
                invalidateViewModels()
                publish()
            }
            return .string(id)
        case "ui.transform.unregister", "messages.interceptor.unregister":
            guard Set(arguments.keys) == ["id"], let id = arguments["id"]?.dgString else { throw DGPluginError(code: "invalid_argument", message: "expected transform id") }
            execution.transforms.removeValue(forKey: id)
            if execution.state == .running {
                invalidateViewModels()
                publish()
            }
            return .null
        case "ui.transform.result", "messages.interceptor.result":
            guard Set(arguments.keys) == ["requestId", "value"], let id = arguments["requestId"]?.dgString, let pending = execution.pendingTransforms[id], pending.result == nil, execution.transforms[pending.registrationId] != nil, ((method == "messages.interceptor.result" && pending.slot == "outgoing" && account.grants.contains(where: { $0.capability == "messages.intercept" && $0.scope == "activeComposer" })) || (method == "ui.transform.result" && pending.slot != "outgoing" && account.grants.contains(where: { $0.capability == "ui.transform" && $0.scope == pending.slot }))), let patch = arguments["value"] else { throw DGPluginError(code: "stale_handle", message: "transform request is no longer current") }
            pending.result = try pending.slot == "outgoing" ? DGPluginOutgoingMessage.apply(input: pending.input, patch: patch) : DGPluginViewTransform.apply(slot: pending.slot, input: pending.input, patch: patch)
            return .null
        case "events.subscribe":
            guard let name = arguments["name"]?.dgString, Self.eventRules[name] != nil, execution.subscriptions.count < 16 else { throw DGPluginError(code: "feature_unavailable", message: "event is not available") }
            execution.subscriptions.insert(name); return .null
        case "events.unsubscribe":
            if let name = arguments["name"]?.dgString { execution.subscriptions.remove(name); execution.events.removeAll { $0.0 == name } }; return .null
        case "theme.get": return .object(["appearance": environment["appearance"] ?? .string("light")])
        case "theme.contribute":
            guard Set(arguments.keys) == ["accent"], let accent = arguments["accent"]?.dgString, ["blue", "green", "purple", "orange"].contains(accent) else { throw DGPluginError(code: "invalid_argument", message: "unknown native plugin-page accent") }
            execution.themeTokens = .object(["accent": .string(accent)])
            return execution.themeTokens
        case "theme.clear": execution.themeTokens = .object([:]); return .null
        case "assets.image":
            guard let path = arguments["path"]?.dgString, path.hasPrefix("assets/") else { throw DGPluginError(code: "invalid_argument", message: "invalid asset path") }
            if let handle = execution.assetHandles[path] { return .string(handle) }
            guard execution.assets.count < 16, let data = execution.assetFiles[path], let raster = DGPluginInstaller.rasterAsset(data), raster.count <= 262144 else { throw DGPluginError(code: "invalid_argument", message: "invalid or excessive installed raster asset") }
            let handle = UUID().uuidString.lowercased()
            execution.assets[handle] = raster
            execution.assetHandles[path] = handle
            return .string(handle)
        case "ui.dispose":
            if let id = arguments["id"]?.dgString, execution.contributions.removeValue(forKey: id) != nil {
                execution.pageTokens.removeValue(forKey: id)
                execution.pagesPending.remove(id)
                execution.pagesClosedDuringRender.remove(id)
                if let cleanup = execution.pageCleanup.removeValue(forKey: id) { DispatchQueue.main.async(execute: cleanup) }
            }
            return .null
        default: return nil
        }
        let originalBytes = try coordinator.stateBytes ?? JSONEncoder().encode(coordinator.state).count
        var totalBytes = originalBytes
        if record.accounts[accountKey] == nil {
            var candidate = coordinator.state
            candidate.installations[index].accounts[accountKey] = account
            totalBytes = try JSONEncoder().encode(candidate).count
        } else { totalBytes += stateDelta }
        guard totalBytes <= 31 * 1024 * 1024 || totalBytes <= originalBytes else { throw DGPluginError(code: "quota_exceeded", message: "device plugin storage quota exceeded") }
        if updatedStorageBytes != nil, let key = arguments["key"]?.dgString, account.storage[key] != self.account(record).storage[key],
           let transform = execution.pendingTransforms.values.first(where: { $0.slot != "outgoing" }), !transform.wroteStorage {
            let now = ProcessInfo.processInfo.systemUptime
            execution.storageTransformTimes.removeAll { now - $0 >= 1 }
            guard execution.storageTransformTimes.count < 8 else {
                throw DGPluginError(code: "rate_limited", message: "repeated storage changes during view updates")
            }
            execution.storageTransformTimes.append(now)
            transform.wroteStorage = true
        }
        coordinator.state.installations[index].accounts[accountKey] = account
        if execution.settingsOnly && record.updateUnconfirmed == true {
            let previous = self.account(record)
            if account.settings != previous.settings || account.storage != previous.storage {
                coordinator.state.installations[index].updateUnconfirmed = nil
            }
        }
        coordinator.stateBytes = totalBytes
        if let bytes = updatedStorageBytes { execution.storageBytes = bytes }
        coordinator.scheduleSave()
        if method == "settings.set" {
            invalidateViewModels()
            coordinator.publishAll()
        } else if let key = arguments["key"]?.dgString, account.storage[key] != self.account(record).storage[key] {
            invalidateStorageViews(execution)
        }
        return .null
    }

    /// An estimate of one entry's share of the encoded storage object: its quoted key, colon, comma and value.
    private static func storageEntryBytes(key: String, value: DGPluginJSON) throws -> Int {
        return try JSONEncoder().encode(key).count + 2 + JSONEncoder().encode(value).count
    }

    private func respond(_ result: Result<DGPluginJSON, DGPluginError>, _ reply: @escaping (String) -> Void) {
        let envelope: DGPluginJSON
        switch result {
        case let .success(value): envelope = .object(["result": value])
        case let .failure(error): envelope = .object(["error": .object(["code": .string(error.code), "message": .string(error.message)])])
        }
        guard let data = try? DGPluginPolicy.encodeReply(envelope), data.count <= DGPluginPolicy.brokerReplyLimit, let value = String(data: data, encoding: .utf8) else { reply("{\"error\":{\"code\":\"quota_exceeded\",\"message\":\"reply exceeds quota\"}}"); return }
        reply(value)
    }

    private func dispatchUICallback(installationId: String, generation: UUID, pageId: String, pageToken: UUID, page: DGPluginJSON, nodeId: String, value: DGPluginJSON, onError: @escaping (DGPluginError) -> Void) {
        let tappedAt = ProcessInfo.processInfo.systemUptime
        coordinator.queue.async {
            guard self.current(installationId, generation), let execution = self.executions[installationId], !execution.finishingSettings, execution.pageTokens[pageId] == pageToken, nodeId.utf8.count <= 64 else { return }
            guard let encoded = try? JSONEncoder().encode(value), encoded.count <= 65000 else { return }
            func findNode(_ nodes: DGPluginJSON?) -> [String: DGPluginJSON]? {
                guard case let .array(items)? = nodes else { return nil }
                for item in items {
                    guard let node = item.dgObject else { continue }
                    if node["id"]?.dgString == nodeId { return node }
                    if let child = findNode(node["children"]) { return child }
                }
                return nil
            }
            guard let node = findNode(page.dgObject?["nodes"]), let type = node["type"]?.dgString,
                  let callbackId = node["callbackId"]?.dgString, callbackId.utf8.count <= 64 else { return }
            let isEdit = ["input", "multiline", "toggle", "slider", "stepper", "select"].contains(type)
            let callback = DGPluginPendingUICallback(pageId: pageId, pageToken: pageToken, callbackId: callbackId, value: value, isEdit: isEdit, nodeId: nodeId, onError: onError, tappedAt: tappedAt)
            if execution.busy || !execution.uiCallbacks.isEmpty {
                if isEdit, let last = execution.uiCallbacks.last, last.isEdit, last.pageToken == pageToken, last.nodeId == nodeId, last.callbackId == callbackId {
                    execution.uiCallbacks[execution.uiCallbacks.count - 1] = callback
                } else {
                    guard execution.uiCallbacks.count < 64 else {
                        DispatchQueue.main.async { onError(DGPluginError(code: "ui_queue_full", message: "plugin is busy, retry the change")) }
                        return
                    }
                    execution.uiCallbacks.append(callback)
                }
                self.drainEvents(id: installationId)
                return
            }
            self.deliverUICallback(installationId: installationId, generation: generation, callback: callback)
        }
    }

    private func deliverUICallback(installationId: String, generation: UUID, callback: DGPluginPendingUICallback) {
        guard self.current(installationId, generation), let execution = executions[installationId], !execution.busy else { return }
        let visible = !execution.finishingSettings && execution.pageTokens[callback.pageId] == callback.pageToken
        guard visible || callback.isEdit else { drainEvents(id: installationId); return }
        execution.busy = true
        execution.commandEpoch = UUID()
        // Five seconds from the tap: a callback that waited in the queue behind slow work does not open the
        // gesture-only methods (draft, selection, file chooser) long after the user acted.
        execution.gestureUntil = visible ? callback.tappedAt + 5 : 0
        let payload = DGPluginJSON.object(["id": .string(callback.callbackId), "value": callback.value])
        guard let data = try? JSONEncoder().encode(payload), data.count <= 65536, let json = String(data: data, encoding: .utf8) else { execution.busy = false; execution.gestureUntil = 0; drainEvents(id: installationId); return }
        execution.callbackContext = execution.pageContexts[callback.pageToken]
        execution.activeUIEdit = callback.isEdit ? callback : nil
        execution.lastUIEvent = (callback.pageToken, callback.tappedAt)
        execution.runtime?.dispatch(kind: "ui", payloadJSON: json) { result in
            self.coordinator.queue.async {
                guard self.current(installationId, generation) else { return }
                execution.busy = false; execution.gestureUntil = 0
                execution.callbackContext = nil
                execution.activeUIEdit = nil
                if case let .failure(error) = result, error.code != "runtime_busy", error.code != "plugin_rejected" {
                    self.fail(id: installationId, message: "plugin interface callback exceeded its budget or stopped")
                    return
                }
                if case let .failure(error) = result, error.code == "runtime_busy" {
                    execution.uiCallbacks.insert(callback, at: 0)
                }
                if case let .failure(error) = result, error.code == "plugin_rejected", error.detail != "cancelled" {
                    let reportedError = DGPluginError(code: error.detail ?? "plugin_error", message: "the plugin interface reported an error")
                    DispatchQueue.main.async { callback.onError(reportedError) }
                }
                self.refreshDeferredViewModels()
                self.drainEvents(id: installationId)
            }
        }
    }

    private func pluginError(_ error: Error) -> DGPluginError { return (error as? DGPluginError) ?? DGPluginError(code: "storage_error", message: "plugin operation failed") }
    private func complete<T>(_ completion: @escaping (Result<T, DGPluginError>) -> Void, error: Error) { let value = pluginError(error); DispatchQueue.main.async { completion(.failure(value)) } }
}
