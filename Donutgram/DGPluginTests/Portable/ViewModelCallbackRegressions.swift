import Foundation
import DGPluginModel
import DGPluginInstaller
import DGPluginHost

private func hostResult<T>(_ operation: (@escaping (Result<T, DGPluginError>) -> Void) -> Void) throws -> T {
    let done = DispatchSemaphore(value: 0)
    var outcome: Result<T, DGPluginError>?
    operation { outcome = $0; done.signal() }
    guard done.wait(timeout: .now() + 8) == .success else { throw DGPluginError(code: "test_timeout", message: "host operation timed out") }
    return try outcome!.get()
}
private func fixture(_ body: String, permissions: [DGPluginPermission]) throws -> DGVerifiedPluginPackage {
    let manifest = DGPluginManifest(id: "dev.example.regression-" + UUID().uuidString.lowercased(), name: "regression", version: "1.0.0", description: "regression", permissions: permissions)
    let json = String(data: try JSONEncoder().encode(manifest), encoding: .utf8)!
    return try DGPluginInstaller.preview(data: Data(("const _plugin = \"donutgram\";\nconst manifest = " + json + ";\nexport default definePlugin(manifest,{async activate(api){" + body + "}});").utf8), fileName: "fixture.donut.js")
}
private func installFixture(_ manager: DGPluginManager, _ package: DGVerifiedPluginPackage) throws -> String {
    let id = try hostResult { manager.install(package, completion: $0) }
    try hostResult { manager.setGrants(id: id, permissions: package.manifest.permissions, completion: $0) }
    try hostResult { manager.setEnabled(id: id, enabled: true, completion: $0) }
    return id
}

private func checkStartupEnvironment() throws {
    let manager = DGPluginManager.shared(accountKey: "startup-environment")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "test"),
        DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
    ]
    let package = try fixture("""
        await api.events.on('plugin.activated', () => api.ui.toast('ready'));
        await api.events.on('locale.changed', e => api.ui.toast(e.data.locale));
        await api.events.on('theme.changed', e => api.ui.toast(e.data.appearance));
        await api.ui.toast('hold');
        """, permissions: permissions)
    let id = try hostResult { manager.install(package, completion: $0) }
    try hostResult { manager.setGrants(id: id, permissions: permissions, completion: $0) }
    let delivered = DispatchSemaphore(value: 0)
    var events: [String] = []
    manager.nativeRequest = { _, _, params, _, done in
        let text = params.objectValue?["text"]?.stringValue ?? ""
        if text == "hold" {
            manager.updateEnvironment(locale: "fr", appearance: "dark")
            manager.updateEnvironment(locale: "ru", appearance: "dark")
            _ = manager.nativeScope(installationId: id)
        } else {
            events.append(text)
            delivered.signal()
        }
        done(.success(.null))
    }
    try hostResult { manager.setEnabled(id: id, enabled: true, completion: $0) }
    for _ in 0..<3 { XCTAssertTrue(delivered.wait(timeout: .now() + 4) == .success) }
    XCTAssertEqual(events, ["ready", "ru", "dark"])
    try hostResult { manager.remove(id: id, completion: $0) }
    manager.nativeRequest = nil
}

private func checkChatActivation() throws {
    let manager = DGPluginManager.shared(accountKey: "chat-activation")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
    ]
    let package = try fixture("""
        const startup = [];
        for (const name of ['plugin.activated', 'account.contextChanged', 'app.foreground']) {
            await api.events.on(name, () => { startup.push(name); });
        }
        await api.events.on('chat.opened', () => api.ui.toast([...startup, 'chat.opened'].join(',')));
        await api.events.on('chat.closed', () => api.ui.toast('close'));
        await api.ui.toast('starting');
        """, permissions: permissions)
    let id = try hostResult { manager.install(package, completion: $0) }
    try hostResult { manager.setGrants(id: id, permissions: permissions, completion: $0) }
    let started = DispatchSemaphore(value: 0)
    let received = DispatchSemaphore(value: 0)
    var resume: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
    var events: [String] = []
    manager.nativeRequest = { _, _, params, _, completion in
        let text = params.objectValue?["text"]?.stringValue ?? ""
        if text == "starting" {
            resume = completion
            started.signal()
        } else {
            events.append(text)
            completion(.success(.null))
            received.signal()
        }
    }
    let enabled = DispatchSemaphore(value: 0)
    manager.setEnabled(id: id, enabled: true) { _ in enabled.signal() }
    XCTAssertTrue(started.wait(timeout: .now() + 4) == .success)
    manager.emitNativeEvent(name: "chat.opened", payload: .object(["hasActiveChat": .bool(true)]))
    resume?(.success(.null))
    XCTAssertTrue(enabled.wait(timeout: .now() + 4) == .success)
    XCTAssertTrue(received.wait(timeout: .now() + 4) == .success)
    manager.setPowerSaving(true)
    manager.setPowerSaving(false)
    XCTAssertTrue(started.wait(timeout: .now() + 4) == .success)
    resume?(.success(.null))
    XCTAssertTrue(received.wait(timeout: .now() + 4) == .success)
    manager.emitNativeEvent(name: "chat.closed", payload: .object(["hasActiveChat": .bool(false)]))
    XCTAssertTrue(received.wait(timeout: .now() + 4) == .success)
    let startup = "plugin.activated,account.contextChanged,app.foreground,chat.opened"
    XCTAssertEqual(events, [startup, startup, "close"])
    try hostResult { manager.remove(id: id, completion: $0) }
    manager.nativeRequest = nil
}

private func checkVisitOverflow(messages: Bool) throws {
    let manager = DGPluginManager.shared(accountKey: "chat-overflow")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "messages.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
    ]
    let id = try installFixture(manager, fixture("""
        let visits = '';
        await api.events.on('chat.opened', async ({data}) => {
            visits += 'o';
            if (data.report) await api.ui.toast(visits);
        });
        await api.events.on('chat.closed', async () => {
            visits += 'c';
            if (visits.endsWith('mc')) await api.ui.toast(visits);
        });
        await api.events.on('message.observed', () => { visits += 'm'; });
        await api.commands.register({id:'hold',title:'hold',placement:'settings',run:()=>api.ui.toast('hold')});
        """, permissions: permissions))
    let entered = DispatchSemaphore(value: 0)
    let received = DispatchSemaphore(value: 0)
    var resume: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
    var events: [String] = []
    manager.nativeRequest = { _, _, params, _, completion in
        let text = params.objectValue?["text"]?.stringValue ?? ""
        if text == "hold" {
            resume = completion
            entered.signal()
        } else {
            events.append(text)
            completion(.success(.null))
            received.signal()
        }
    }
    func visit(_ open: Bool) {
        manager.emitNativeEvent(name: open ? "chat.opened" : "chat.closed", payload: .object(["hasActiveChat": .bool(open)]))
    }
    manager.runCommand(installationId: id, commandId: "hold") { _ in }
    XCTAssertTrue(entered.wait(timeout: .now() + 4) == .success)
    if messages {
        visit(true)
        for _ in 0..<15 {
            manager.emitNativeEvent(name: "message.observed", payload: .object(["text": .string("item")]), installationId: id)
        }
        visit(false)
    } else {
        for _ in 0..<8 { visit(true); visit(false) }
        manager.emitNativeEvent(name: "chat.opened", payload: .object(["hasActiveChat": .bool(true), "report": .bool(true)]))
    }
    resume?(.success(.null))
    XCTAssertTrue(received.wait(timeout: .now() + 4) == .success)
    XCTAssertEqual(events, [messages ? "o" + String(repeating: "m", count: 14) + "c" : String(repeating: "oc", count: 7) + "o"])
    if !messages { visit(false) }
    try hostResult { manager.remove(id: id, completion: $0) }
    manager.nativeRequest = nil
}

private func checkQueuedVisits() throws {
    let manager = DGPluginManager.shared(accountKey: "chat-queue")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "messages.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
    ]
    let id = try installFixture(manager, fixture("""
        const visits = [];
        await api.events.on('chat.opened', () => { visits.push('open'); });
        await api.events.on('chat.closed', () => { visits.push('close'); });
        await api.events.on('message.observed', ({data}) => { visits.push(data.text); });
        await api.events.on('locale.changed', ({data}) => api.ui.toast([...visits, data.locale].join(',')));
        await api.commands.register({id:'hold',title:'hold',placement:'settings',run:()=>api.ui.toast('hold')});
        """, permissions: permissions))
    let entered = DispatchSemaphore(value: 0)
    let received = DispatchSemaphore(value: 0)
    var resume: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
    var events: [String] = []
    manager.nativeRequest = { _, _, params, _, completion in
        let text = params.objectValue?["text"]?.stringValue ?? ""
        if text == "hold" {
            resume = completion
            entered.signal()
        } else {
            events.append(text)
            completion(.success(.null))
            received.signal()
        }
    }
    manager.runCommand(installationId: id, commandId: "hold") { _ in }
    XCTAssertTrue(entered.wait(timeout: .now() + 4) == .success)
    for value in ["one", "two"] {
        manager.emitNativeEvent(name: "chat.opened", payload: .object(["hasActiveChat": .bool(true)]))
        manager.emitNativeEvent(name: "message.observed", payload: .object(["text": .string(value)]), installationId: id)
        manager.emitNativeEvent(name: "chat.closed", payload: .object(["hasActiveChat": .bool(false)]))
        manager.emitNativeEvent(name: "locale.changed", payload: .object(["locale": .string(value)]))
    }
    resume?(.success(.null))
    let expected = ["open,one,close,open,two,close,two"]
    for _ in expected { XCTAssertTrue(received.wait(timeout: .now() + 4) == .success) }
    XCTAssertEqual(events, expected)
    try hostResult { manager.remove(id: id, completion: $0) }
    manager.nativeRequest = nil
}

private func checkInterceptorResume() throws {
    let manager = DGPluginManager.shared(accountKey: "outgoing-resume")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let id = try installFixture(manager, fixture("await api.messages.beforeSend({id:'stop'}, () => ({cancel:true}));", permissions: [
        DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test")
    ]))
    func intercept() throws -> String? { try hostResult { manager.interceptOutgoingText("abc", completion: $0) } }
    XCTAssertNil(try intercept())
    for disable in [false, true] {
        manager.setTestRequestWindow(id: id, requests: 600, remaining: 0.8)
        manager.setForegroundActive(false)
        manager.setForegroundActive(true)
        XCTAssertNil(manager.nativeScope(installationId: id))
        XCTAssertTrue(manager.interceptsOutgoingMessages)
        do {
            _ = try intercept()
            XCTAssertTrue(false, "message passed while the interceptor was suspended")
        } catch let error as DGPluginError { XCTAssertEqual(error.code, "interceptor_starting") }
        if disable {
            try hostResult { manager.setEnabled(id: id, enabled: false, completion: $0) }
            XCTAssertFalse(manager.interceptsOutgoingMessages)
            XCTAssertEqual(try intercept(), "abc")
        } else {
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            while manager.installations.first(where: { $0.id == id })?.state != .running && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            XCTAssertNil(try intercept())
        }
    }
    try hostResult { manager.remove(id: id, completion: $0) }
}

private func checkEventQuota() throws {
    let manager = DGPluginManager.shared(accountKey: "event-quota")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test"),
        DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
    ]
    let id = try installFixture(manager, fixture("""
        await api.events.on('chat.opened', async () => { await api.settings.get(); await api.settings.get(); });
        await api.events.on('chat.closed', async () => { await api.settings.get(); });
        await api.events.on('locale.changed', () => api.ui.toast('resumed'));
        """, permissions: permissions))
    let resumed = DispatchSemaphore(value: 0)
    manager.nativeRequest = { _, _, _, _, completion in
        completion(.success(.null))
        resumed.signal()
    }
    manager.setTestRequestWindow(id: id, requests: 599, remaining: 0.6)
    for _ in 0..<4 {
        manager.emitNativeEvent(name: "chat.opened", payload: .object(["hasActiveChat": .bool(true)]))
        manager.emitNativeEvent(name: "chat.closed", payload: .object(["hasActiveChat": .bool(false)]))
    }
    manager.emitNativeEvent(name: "locale.changed", payload: .object(["locale": .string("en")]))
    XCTAssertTrue(resumed.wait(timeout: .now() + 4) == .success)
    XCTAssertTrue(manager.installations.contains { $0.id == id && $0.enabled })
    manager.setTestRequestWindow(id: id, requests: 600, remaining: 0.8)
    manager.setForegroundActive(false)
    manager.setForegroundActive(true)
    XCTAssertNil(manager.nativeScope(installationId: id))
    let deadline = ProcessInfo.processInfo.systemUptime + 4
    while ProcessInfo.processInfo.systemUptime < deadline && !manager.installations.contains(where: { $0.id == id && $0.state == .running }) {
        Thread.sleep(forTimeInterval: 0.02)
    }
    XCTAssertTrue(manager.installations.contains { $0.id == id && $0.state == .running })
    try hostResult { manager.remove(id: id, completion: $0) }
    manager.nativeRequest = nil
}

private func checkSameSlotStorage() throws {
    let manager = DGPluginManager.shared(accountKey: "same-slot-storage")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let id = try installFixture(manager, fixture("""
        await api.transforms.register({id:'list',slot:'chatList'},async ({items}) => {
            if (items[0].unread === 2) await api.storage.set('seen',true);
            return {hidden:(await api.storage.get('seen')) ? ['item'] : []};
        });
        """, permissions: [
            DGPluginPermission(capability: "ui.transform", scope: "chatList", reason: "test"),
            DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "test")
        ]))
    func check(_ unread: Double, visible: Bool) {
        let row = DGPluginJSON.object(["handle": .string("item"), "title": .string("chat"), "unread": .number(unread), "pinned": .bool(false)])
        let anchor = DGPluginJSON.object(["handle": .string("anchor"), "title": .string("other"), "unread": .number(0), "pinned": .bool(false)])
        let input = DGPluginJSON.object(["items": .array([row, anchor])])
        let done = DispatchSemaphore(value: 0)
        XCTAssertNil(manager.resolvedViewModel(slot: "chatList", input: input, update: { done.signal() }))
        XCTAssertTrue(done.wait(timeout: .now() + 4) == .success)
        XCTAssertEqual(manager.resolvedViewModel(slot: "chatList", input: input, update: {}), visible ? input : .object(["items": .array([anchor])]))
    }
    check(1, visible: true)
    let before = manager.viewTransformState(slot: "chatList")
    check(2, visible: false)
    XCTAssertTrue(manager.viewTransformState(slot: "chatList").requiresUpdate(from: before))
    check(1, visible: false)
    try hostResult { manager.remove(id: id, completion: $0) }
}

private func checkCrossSlotStorage() throws {
    let manager = DGPluginManager.shared(accountKey: "cross-slot-storage")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let permissions = [
        DGPluginPermission(capability: "ui.transform", scope: "chatList", reason: "test"),
        DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "test"),
        DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "test")
    ]
    let id = try installFixture(manager, fixture("""
        await api.transforms.register({id:'profile',slot:'profile'},async () => {
            const show = await api.storage.get('show');
            if (show) await api.storage.set('seen',true);
            return {hide:[show ? 'files' : 'media']};
        });
        await api.transforms.register({id:'list',slot:'chatList'},async () => {
            await api.storage.set('show',true);
            return {hidden:(await api.storage.get('seen')) ? ['item'] : []};
        });
        """, permissions: permissions))
    let media = DGPluginJSON.object(["id": .string("media"), "empty": .bool(true)])
    let files = DGPluginJSON.object(["id": .string("files"), "empty": .bool(true)])
    let profile = DGPluginJSON.object(["panes": .array([media, files])])
    let row = DGPluginJSON.object(["handle": .string("item"), "title": .string("chat"), "unread": .number(1), "pinned": .bool(false)])
    let list = DGPluginJSON.object(["items": .array([row])])
    func check(_ slot: String, _ input: DGPluginJSON, _ expected: DGPluginJSON) {
        let before = manager.viewTransformState(slot: slot).revision
        let done = DispatchSemaphore(value: 0)
        XCTAssertNil(manager.resolvedViewModel(slot: slot, input: input, update: { done.signal() }))
        XCTAssertTrue(done.wait(timeout: .now() + 4) == .success)
        XCTAssertEqual(manager.viewTransformState(slot: slot).revision, before)
        XCTAssertEqual(manager.resolvedViewModel(slot: slot, input: input, update: {}), expected)
    }
    check("profile", profile, .object(["panes": .array([files])]))
    check("chatList", list, list)
    check("profile", profile, .object(["panes": .array([media])]))
    check("chatList", list, .object(["items": .array([])]))
    XCTAssertEqual(manager.resolvedViewModel(slot: "profile", input: profile, update: {}), .object(["panes": .array([media])]))
    try hostResult { manager.remove(id: id, completion: $0) }
}

private func checkStorageFeedback() throws {
    let manager = DGPluginManager.shared(accountKey: "storage-feedback")
    manager.setAccountActive(true)
    manager.setForegroundActive(true)
    manager.setGloballyEnabled(true)
    let id = try installFixture(manager, fixture("""
        let counter = 0;
        async function write() {
            try { await api.storage.set('updates', ++counter); }
            catch(e) { if(e.code !== 'rate_limited')throw e; }
        }
        await api.transforms.register({id:'profile',slot:'profile'},async () => {
            await write(); return {hide:['media']};
        });
        await api.transforms.register({id:'list',slot:'chatList'},async () => {
            await write(); return {hidden:['item']};
        });
        """, permissions: [
            DGPluginPermission(capability: "ui.transform", scope: "chatList", reason: "test"),
            DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "test"),
            DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "test")
        ]))
    let profile = DGPluginJSON.object(["panes": .array([.object(["id": .string("media"), "empty": .bool(true)])])])
    let list = DGPluginJSON.object(["items": .array([.object(["handle": .string("item"), "title": .string("chat"), "unread": .number(1), "pinned": .bool(false)])])])
    var settled = false
    for i in 0 ..< 32 {
        let done = DispatchSemaphore(value: 0)
        let slot = i % 2 == 0 ? "profile" : "chatList"
        let input = i % 2 == 0 ? profile : list
        if let result = manager.resolvedViewModel(slot: slot, input: input, update: { done.signal() }) {
            XCTAssertNotEqual(result, input)
            settled = true
            break
        }
        XCTAssertEqual(done.wait(timeout: .now() + 4), .success)
    }
    XCTAssertTrue(settled)
    XCTAssertEqual(manager.installations.first { $0.id == id }?.state, .running)
    try hostResult { manager.remove(id: id, completion: $0) }
}

func runViewModelCallbackRegressions() throws {
    try checkStorageFeedback()
    try checkSameSlotStorage()
    try checkCrossSlotStorage()
    try checkInterceptorResume()
    try checkEventQuota()
    try checkVisitOverflow(messages: false)
    try checkVisitOverflow(messages: true)
    try checkQueuedVisits()
    try checkStartupEnvironment()
    try checkChatActivation()
    do {
        let manager = DGPluginManager.shared(accountKey: "view-quota")
        manager.setAccountActive(true)
        manager.setForegroundActive(true)
        manager.setGloballyEnabled(true)
        let permissions = [DGPluginPermission(capability: "ui.transform", scope: "chatList", reason: "test")]
        let id = try installFixture(manager, fixture("await api.transforms.register({id:'filter',slot:'chatList'},async()=>{await api.settings.get();return {hidden:['item']}});", permissions: permissions))
        for index in 1...603 {
            let item = DGPluginJSON.object(["handle": .string("item"), "title": .string("chat"), "unread": .number(Double(index)), "pinned": .bool(false)])
            let input = DGPluginJSON.object(["items": .array([item])])
            let done = DispatchSemaphore(value: 0)
            _ = manager.resolvedViewModel(slot: "chatList", input: input, update: { done.signal() })
            guard done.wait(timeout: .now() + 4) == .success else { throw DGPluginError(code: "test_timeout", message: "quota projection stalled") }
            let result = manager.resolvedViewModel(slot: "chatList", input: input, update: {})
            XCTAssertEqual(result, index < 600 ? .object(["items": .array([])]) : input)
        }
        XCTAssertTrue(manager.viewTransformState(slot: "chatList").active)
        try hostResult { manager.remove(id: id, completion: $0) }
    }
    for mode in ["pending", "deferred", "invalidated"] {
        let manager = DGPluginManager.shared(accountKey: "view-callback-" + mode)
        manager.setAccountActive(true)
        manager.setForegroundActive(true)
        manager.setGloballyEnabled(true)
        let permissions = [DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "test"), DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")]
        let id = try installFixture(manager, fixture("await api.transforms.register({id:'hide',slot:'profile'},async()=>{await api.ui.toast('hold');return {hide:['media']}});await api.commands.register({id:'hold',title:'hold',placement:'settings',run:()=>api.ui.toast('hold')});", permissions: permissions))
        let entered = DispatchSemaphore(value: 0)
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        manager.nativeRequest = { _, _, _, _, completion in reply = completion; entered.signal() }
        let commandDone = DispatchSemaphore(value: 0)
        if mode == "deferred" {
            manager.runCommand(installationId: id, commandId: "hold") { _ in commandDone.signal() }
            XCTAssertTrue(entered.wait(timeout: .now() + 4) == .success)
        }
        let input: DGPluginJSON = .object(["panes": .array([.object(["id": .string("media"), "empty": .bool(true)])])])
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        _ = manager.transformedViewModel(slot: "profile", input: input, update: { first.signal() })
        if mode != "deferred" { XCTAssertTrue(entered.wait(timeout: .now() + 4) == .success) }
        _ = manager.transformedViewModel(slot: "profile", input: input, update: { second.signal() })
        var waiting: [DispatchSemaphore] = []
        if mode == "deferred" {
            for index in 1...17 {
                let signal = DispatchSemaphore(value: 0)
                waiting.append(signal)
                let model = DGPluginJSON.object(["panes": .array([.object(["id": .string("pane-\(index)"), "empty": .bool(true)])])])
                _ = manager.transformedViewModel(slot: "profile", input: model, update: { signal.signal() })
            }
        }
        let barrier = DispatchSemaphore(value: 0)
        DGPluginManager.setTestIOFailure(nil) { barrier.signal() }
        XCTAssertTrue(barrier.wait(timeout: .now() + 4) == .success)
        if mode == "invalidated" { try hostResult { manager.setGrants(id: id, permissions: [], completion: $0) } }
        reply?(.success(.null))
        XCTAssertTrue(first.wait(timeout: .now() + 4) == .success, "first consumer " + mode)
        XCTAssertTrue(second.wait(timeout: .now() + 4) == .success, "second consumer " + mode)
        for signal in waiting {
            XCTAssertTrue(signal.wait(timeout: .now() + 4) == .success, "consumer lost when the view queue filled")
        }
        if mode == "pending" { XCTAssertNotEqual(manager.transformedViewModel(slot: "profile", input: input, update: {}), input) }
        if mode == "invalidated" { XCTAssertEqual(manager.transformedViewModel(slot: "profile", input: input, update: {}), input) }
        if mode == "deferred" { XCTAssertTrue(commandDone.wait(timeout: .now() + 4) == .success) }
        try hostResult { manager.remove(id: id, completion: $0) }
        manager.nativeRequest = nil
    }
    print("all consumers notified for pending, deferred and invalidated transforms: passed")
}
