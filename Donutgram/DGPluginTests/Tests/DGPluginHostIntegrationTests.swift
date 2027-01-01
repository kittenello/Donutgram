import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import XCTest
import DGPluginModel
import DGPluginInstaller
import DGPluginHost

final class DGPluginHostIntegrationTests: XCTestCase {
    private let testAccountKey = "plugin-test-" + UUID().uuidString
    private var manager: DGPluginManager!
    private var installedIds: [String] = []
    #if canImport(CryptoKit)
    private let signingKey = Curve25519.Signing.PrivateKey()
    #endif

    override func setUpWithError() throws {
        self.manager = DGPluginManager.shared(accountKey: self.testAccountKey)
        self.manager.setAccountActive(true)
        // Plugins start only in the foreground, and the app's host starts in the background until it becomes active.
        self.manager.setForegroundActive(true)
        self.manager.setGloballyEnabled(true)
    }

    override func tearDownWithError() throws {
        if let manager = self.manager {
            for id in self.installedIds {
                _ = self.result { manager.remove(id: id, completion: $0) }
            }
            manager.nativeRequest = nil
            manager.nativeCallbackError = nil
            manager.setAccountActive(false)
        }
    }

    private func result<T>(_ operation: (@escaping (Result<T, DGPluginError>) -> Void) -> Void) -> Result<T, DGPluginError> {
        let expectation = self.expectation(description: "host operation")
        var result: Result<T, DGPluginError>?
        operation { result = $0; expectation.fulfill() }
        self.wait(for: [expectation], timeout: 5)
        return result ?? .failure(DGPluginError(code: "test_timeout", message: "host operation did not complete"))
    }

    private func package(id: String = "dev.example.test-" + UUID().uuidString.lowercased(), version: String = "1.0.0", profile: String = "localPrivate", permissions: [DGPluginPermission] = [], optionalPermissions: [DGPluginPermission] = [], schema: DGPluginJSON? = nil, signed: Bool = false, body: String) throws -> DGVerifiedPluginPackage {
        let manifest = DGPluginManifest(id: id, name: "host test", version: version, description: "host integration fixture", permissions: permissions, optionalPermissions: optionalPermissions, settingsSchema: schema, profile: profile)
        let manifestData = try JSONEncoder().encode(manifest)
        let json = String(decoding: manifestData, as: UTF8.self)
        let source = "const _plugin = \"donutgram\";\nconst manifest = " + json + ";\nexport default definePlugin(manifest,{async activate(api){" + body + "}});"
        let sourceData = Data(source.utf8)
        if signed {
            #if canImport(CryptoKit)
            let archive = try dgSignedPluginTestArchive(manifestData: manifestData, sourceData: sourceData, signingKey: self.signingKey)
            return try DGPluginInstaller.preview(data: archive, fileName: "fixture.dgplugin")
            #else
            try XCTSkipIf(true, "signed updates require native signature verification")
            #endif
        }
        return try DGPluginInstaller.preview(data: sourceData, fileName: "fixture.donut.js")
    }

    func testStorageRejectsEquivalentKeysAndPreservesStringValues() throws {
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "test")
        let field = DGPluginJSON.object(["type": .string("string"), "title": .string("label"), "default": .string("")])
        let schema = DGPluginJSON.object(["type": .string("object"), "properties": .object(["label": field])])
        let plugin = try self.package(permissions: [storage], schema: schema, body: """
            const a = 'caf\\u00e9', b = 'cafe\\u0301';
            async function reject(action) {
                try { await action() } catch (e) { if (e.code === 'invalid_argument') return; throw e }
                throw Error('accepted colliding keys')
            }
            await api.storage.set(a, 'A');
            await reject(() => api.storage.set(b, 'B'));
            await reject(() => api.storage.remove(b));
            await reject(() => api.storage.set('nested', [{[a]:1,[b]:2}]));
            if (await api.storage.get(a) !== 'A' || await api.storage.get('nested') !== null) throw Error('storage changed');
            await api.storage.set('pairs', [{[a]: b}, {[b]: a}]);
            await api.settings.set({label:a});
            await api.settings.set({label:b});
            if ((await api.settings.get()).label !== b) throw Error('lost exact spelling');
            """)
        let id = try self.install(plugin, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
    }

    func testJavaScriptSettingsPatchPreservesOtherValues() throws {
        let field = DGPluginJSON.object(["type": .string("boolean"), "title": .string("option"), "default": .bool(true)])
        let schema = DGPluginJSON.object(["type": .string("object"), "properties": .object(["enabled": field, "other": field])])
        let package = try self.package(schema: schema, body: """
            await api.settings.set({enabled:false});
            await api.settings.set({other:false});
            await api.settings.set({});
            const values = await api.settings.get();
            if (values.enabled !== false || values.other !== false) throw Error("missing settings");
            """)
        let id = try self.install(package)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.settings, ["enabled": .bool(false), "other": .bool(false)])
    }

    func testSingleSettingUpdatesMergeWithCurrentAccountValues() throws {
        let schema: DGPluginJSON = .object(["type": .string("object"), "properties": .object(["first": .object(["type": .string("boolean"), "title": .string("first"), "default": .bool(false)]), "second": .object(["type": .string("boolean"), "title": .string("second"), "default": .bool(false)])])])
        let package = try self.package(schema: schema, body: "")
        let id = try self.install(package)
        let completed = [self.expectation(description: "first setting saved"), self.expectation(description: "second setting saved")]
        for (index, key) in ["first", "second"].enumerated() {
            self.manager.updateSetting(id: id, key: key, value: .bool(true), reviewedDigest: package.digest) { result in
                if case let .failure(error) = result { XCTFail(error.message) }
                completed[index].fulfill()
            }
        }
        self.wait(for: completed, timeout: 5)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.settings, ["first": .bool(true), "second": .bool(true)])
        XCTAssertThrowsError(try self.result { self.manager.updateSetting(id: id, key: "first", value: .bool(false), reviewedDigest: "stale", completion: $0) }.get())
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.settings["first"], .bool(true))
    }

    func testRemovingAccountDiscardsItsSettingsAndRejectsLateWrites() throws {
        let key = "retired-" + UUID().uuidString
        let other = DGPluginManager.shared(accountKey: key)
        let schema = DGPluginJSON.object(["type": .string("object"), "properties": .object(["flag": .object(["title": .string("flag"), "type": .string("boolean")])])])
        let package = try self.package(schema: schema, body: "")
        let id = try self.install(package)
        try self.result { self.manager.updateSettings(id: id, values: ["flag": .bool(true)], completion: $0) }.get()
        try self.result { other.updateSettings(id: id, values: ["flag": .bool(false)], completion: $0) }.get()
        DGPluginManager.removeAccount(key: key)
        XCTAssertThrowsError(try self.result { other.updateSettings(id: id, values: [:], completion: $0) }.get())
        XCTAssertTrue(other.installations.isEmpty)
        XCTAssertTrue(DGPluginManager.shared(accountKey: key).installations.isEmpty)
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.settings["flag"], .bool(true))
    }

    func testReconcileDropsOrphanedPluginAccountAndKeepsOtherAccounts() throws {
        let kept = UUID().uuidString
        let live = DGPluginManager.shared(accountKey: kept)
        let stale = DGPluginManager.shared(accountKey: UUID().uuidString)
        let field = DGPluginJSON.object(["type": .string("boolean"), "title": .string("flag")])
        let schema = DGPluginJSON.object(["type": .string("object"), "properties": .object(["flag": field])])
        let id = try self.install(self.package(schema: schema, body: ""))
        for manager in [live, stale] {
            try self.result { manager.updateSettings(id: id, values: ["flag": .bool(true)], completion: $0) }.get()
        }
        DGPluginManager.reconcileAccounts(retaining: [kept, self.testAccountKey])
        XCTAssertThrowsError(try self.result { stale.updateSettings(id: id, values: [:], completion: $0) }.get())
        XCTAssertTrue(stale.installations.isEmpty)
        XCTAssertEqual(live.installations.first { $0.id == id }?.settings["flag"], .bool(true))
    }

    func testSingleGrantUpdatesRetainOtherQueuedChanges() throws {
        let first = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "first")
        let second = DGPluginPermission(capability: "messages.selection.read", scope: "activeSelection", reason: "second")
        let package = try self.package(optionalPermissions: [first, second], body: "")
        let id = try self.install(package)
        let completed = [self.expectation(description: "first grant saved"), self.expectation(description: "second grant saved")]
        for (index, permission) in [first, second].enumerated() {
            self.manager.setGrant(id: id, permission: permission, granted: true, reviewedDigest: package.digest) { result in
                if case let .failure(error) = result { XCTFail(error.message) }
                completed[index].fulfill()
            }
        }
        self.wait(for: completed, timeout: 5)
        let expected = Set([first, second].map(DGPluginPolicy.permissionKey))
        XCTAssertEqual(Set((self.manager.installations.first(where: { $0.id == id })?.grants ?? []).map(DGPluginPolicy.permissionKey)), expected)
        try self.result { self.manager.setGrant(id: id, permission: first, granted: false, reviewedDigest: package.digest, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.grants, [second])
        XCTAssertThrowsError(try self.result { self.manager.setGrant(id: id, permission: second, granted: false, reviewedDigest: "stale", completion: $0) }.get())
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.grants, [second])
    }

    func testConsoleIsBoundedAndIsolated() throws {
        let plugin = try self.package(body: "console.log({toString(){throw Error('unexpected coercion')}});for(let i=0;i<60;i++)console.warn('line',i)")
        let id = try self.install(plugin)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let lines = self.manager.logs(id: id)
        XCTAssertEqual(lines.count, 50)
        XCTAssertTrue(lines.first?.hasSuffix("log [object]") == true)
        XCTAssertTrue(lines.last?.hasSuffix("warn line 48") == true)
        XCTAssertTrue(DGPluginManager.shared(accountKey: UUID().uuidString).logs(id: id).isEmpty)
        try self.result { self.manager.resetData(id: id, completion: $0) }.get()
        XCTAssertTrue(self.manager.logs(id: id).isEmpty)
    }

    func testFirstActivationHoldsOutgoingTextUntilRegistrationCompletes() throws {
        let grants = [
            DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test"),
            DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
        ]
        let plugin = try self.package(permissions: grants, body: "await api.ui.toast('wait'); await api.messages.beforeSend({id:'stop'},()=>({cancel:true}));")
        let id = try self.install(plugin, permissions: grants)
        let manager = self.manager!
        manager.nativeRequest = { _, _, _, _, reply in
            XCTAssertTrue(manager.interceptsOutgoingMessages)
            manager.interceptOutgoingText("abc") { result in
                if case let .failure(error) = result { XCTAssertEqual(error.code, "interceptor_starting") }
                else { XCTFail("text passed while starting") }
                reply(.success(.null))
            }
        }
        try self.result { manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertNil(try self.result { manager.interceptOutgoingText("abc", completion: $0) }.get())
    }

    func testMemoryWarningPreservesRunningCommands() throws {
        let permission = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "commands")
        let plugin = try self.package(permissions: [permission], body: "let value=0;await api.commands.register({id:'step',title:'step',placement:'settings',run:n=>{if(++value!==n) throw Error('lost state')}})")
        let id = try self.install(plugin, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "step", input: .number(1), completion: $0) }.get()
        DGPluginManager.handleMemoryWarning()
        try self.result { self.manager.runCommand(installationId: id, commandId: "step", input: .number(2), completion: $0) }.get()
    }

    func testCommandLimitMatchesRuntime() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "commands")
        let plugin = try self.package(permissions: [ui], body: """
            for (let i=0;i<64;i++) await api.commands.register({id:'c'+i,title:'test',placement:'settings',run(){}});
            try { await api.commands.register({id:'extra',title:'test',placement:'settings',run(){}}); throw Error('overflow'); }
            catch (e) { if (e.code !== 'invalid_command') throw e; }
            """)
        let id = try self.install(plugin, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(self.manager.commands.filter { $0.installationId == id }.count, 64)
    }

    func testStartupPublishesCommandsTogether() throws {
        let permission = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "commands")
        let plugin = try self.package(permissions: [permission], body: "for(let i=0;i<16;i++)await api.commands.register({id:'c'+i,title:'c',placement:'settings',run:()=>{}})")
        let id = try self.install(plugin, permissions: [permission])
        var notifications = 0
        let token = self.manager.observe { notifications += 1 }
        defer { self.manager.removeObserver(token) }
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(self.manager.commands.filter { $0.installationId == id }.count, 16)
        XCTAssertTrue(notifications <= 3)
    }

    func testStoppingActivationAlwaysCompletesItsEnableRequest() throws {
        let package = try self.package(body: "while(true){}")
        let id = try self.install(package)
        let completed = self.expectation(description: "cancelled activation completed")
        var completions = 0
        self.manager.setEnabled(id: id, enabled: true) { result in
            completions += 1
            if case let .failure(error) = result { XCTAssertEqual(error.code, "cancelled") }
            else { XCTFail("stopped activation succeeded") }
            completed.fulfill()
        }
        self.manager.setForegroundActive(false)
        self.wait(for: [completed], timeout: 5)
        XCTAssertEqual(completions, 1)
        XCTAssertNil(self.manager.nativeScope(installationId: id))
    }

    func testSelectedFileReadSurvivesPickerWaitWithoutRenewingOtherGestures() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "file command")
        let files = DGPluginPermission(capability: "files.userSelected", scope: "selectedFile", reason: "selected file")
        let composer = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "gesture test")
        let package = try self.package(permissions: [ui, files, composer], body: """
            await api.commands.register({id:'file',title:'file',placement:'settings',run:async()=>{
                const file=await api.files.pick();
                let denied=false;try{await api.composer.getActiveDraft()}catch(e){denied=e.code==='permission_denied'}
                if(!denied)throw Error('picker renewed unrelated gesture');
                const value=await api.files.read({handle:file.handle});
                if(value.text!=='selected text')throw Error('selected file unreadable');
            }});
            """)
        let id = try self.install(package, permissions: [ui, files, composer])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let picked = self.expectation(description: "native picker remained current after gesture timeout")
        let read = self.expectation(description: "selected handle reached file adapter")
        self.manager.nativeRequest = { _, method, params, valid, completion in
            if method == "files.pick" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.2) {
                    XCTAssertTrue(valid())
                    completion(.success(.object(["handle": .string("selected-file")])))
                    picked.fulfill()
                }
            } else if method == "files.read" {
                XCTAssertTrue(valid())
                XCTAssertEqual(params.objectValue?["handle"], .string("selected-file"))
                completion(.success(.object(["text": .string("selected text")])))
                read.fulfill()
            } else {
                XCTFail("expired gesture reached native adapter: " + method)
                completion(.failure(DGPluginError(code: "permission_denied", message: "expired gesture")))
            }
        }
        let completed = self.expectation(description: "file command completed")
        self.manager.runCommand(installationId: id, commandId: "file") { result in
            if case let .failure(error) = result { XCTFail("file command failed: " + error.code) }
            completed.fulfill()
        }
        self.wait(for: [picked, read, completed], timeout: 9)
    }

    func testDisabledSettingsKeepChatHandlersAndSavedEnableStateOff() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "save local settings")
        let intercept = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "normal execution only")
        let package = try self.package(permissions: [ui, storage, intercept], body: """
            await api.messages.beforeSend({id:'replace'},()=>({text:'must stay off'}));
            await api.commands.register({id:'chat',title:'chat',placement:'composer',run:async()=>{throw Error('chat ran')}});
            await api.events.on('chat.opened',async()=>{throw Error('chat event ran')});
            await api.commands.register({id:'settings',title:'settings',placement:'settings',run:async()=>{await api.storage.set('saved','yes')}});
            """)
        let id = try self.install(package)
        self.manager.setGloballyEnabled(false)
        let owner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        XCTAssertFalse(self.manager.globallyEnabled)
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertEqual(item.state, .installedDisabled)
        XCTAssertTrue(item.grants.isEmpty)
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(self.manager.commands.filter { $0.installationId == id }.map { $0.id }, ["settings"])
        try self.result { self.manager.runCommand(installationId: id, commandId: "settings", completion: $0) }.get()
        XCTAssertThrowsError(try self.result { self.manager.runCommand(installationId: id, commandId: "chat", completion: $0) }.get())
        self.manager.closeSettings(id: id, owner: owner)
        let secondOwner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: secondOwner, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "settings", completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: secondOwner)
        XCTAssertThrowsError(try self.result { self.manager.runCommand(installationId: id, commandId: "settings", completion: $0) }.get())
        XCTAssertTrue(self.manager.installations.first { $0.id == id }?.grants.isEmpty == true)
    }

    func testClosedChatNoticesDoNotDisableEventSubscribers() throws {
        let grants = [
            DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test"),
            DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test")
        ]
        let plugin = try self.package(permissions: grants, body: """
            let count = 0;
            await api.events.on('chat.closed',async()=>{
                if ((await api.capabilities.list())['ui.toast']) await api.ui.toast('closed');
                if (++count === 5) await api.commands.register({id:'check',title:'check',placement:'settings',run:()=>{}});
            });
            """)
        let id = try self.install(plugin, permissions: grants)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let completed = self.expectation(description: "all five events completed")
        let manager = self.manager!
        var reported = false
        let observer = manager.observe {
            if !reported, manager.commands.contains(where: { $0.installationId == id && $0.id == "check" }) {
                reported = true
                completed.fulfill()
            }
        }
        defer { manager.removeObserver(observer) }
        for _ in 0 ..< 5 {
            let delivered = self.expectation(description: "toast requested")
            let owner = UUID()
            self.manager.bindNativeRequest(owner: owner) { _, _, _, _, done in
                done(.failure(DGPluginError(code: "cancelled", message: "screen closed")))
                delivered.fulfill()
            }
            self.manager.unbindNativeRequest(owner: UUID())
            self.manager.emitNativeEvent(name: "chat.closed", payload: .object([:]))
            self.wait(for: [delivered], timeout: 3)
            self.manager.unbindNativeRequest(owner: owner)
            XCTAssertTrue(self.manager.nativeRequest == nil)
        }
        self.wait(for: [completed], timeout: 3)
        XCTAssertEqual(manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testNestedScreenBindingsRestoreAllAdapters() {
        let chat = UUID()
        let settings = UUID()
        let detail = UUID()
        var calls: [Int] = []
        func bind(_ owner: UUID, _ number: Int) {
            self.manager.bindNativeRequest(owner: owner, render: { _, _, _, _, _, _, _ in
                calls.append(number)
                return .success({})
            }, callbackError: { _, _, _ in calls.append(number) }) { _, _, _, _, reply in
                calls.append(number)
                reply(.success(.null))
            }
        }
        func check(_ number: Int) {
            calls.removeAll()
            self.manager.nativeRequest?("id", "ui.toast", .null, { true }, { _ in })
            _ = self.manager.nativeRender?("id", .null, "name", { true }, { _ in nil }, { _, _ in }, {})
            self.manager.nativeCallbackError?("id", "page", DGPluginError(code: "test", message: "test"))
            XCTAssertEqual(calls, [number, number, number])
        }
        bind(chat, 1)
        for _ in 0 ..< 500 {
            bind(settings, 2)
            bind(settings, 3)
            bind(detail, 4)
            self.manager.unbindNativeRequest(owner: settings)
            check(4)
            self.manager.unbindNativeRequest(owner: detail)
            check(1)
        }
        self.manager.unbindNativeRequest(owner: chat)
        XCTAssertTrue(self.manager.nativeRequest == nil)
        XCTAssertTrue(self.manager.nativeRender == nil)
        XCTAssertTrue(self.manager.nativeCallbackError == nil)
    }

    func testChatCloseReportsRemainingVisibleChats() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test")
        let chat = DGPluginPermission(capability: "chats.metadata.read", scope: "selectedChats", reason: "test")
        let plugin = try self.package(permissions: [ui, chat], body: """
            await api.events.on('chat.closed', ({data}) => api.ui.toast(String(data.hasActiveChat)));
            """)
        let id = try self.install(plugin, permissions: [ui, chat])
        let first = self.expectation(description: "another chat remains")
        let last = self.expectation(description: "last chat closed")
        var notices: [String] = []
        self.manager.nativeRequest = { _, _, params, _, done in
            notices.append(params.objectValue?["text"]?.stringValue ?? "")
            done(.success(.null))
            if notices.count == 1 { first.fulfill() }
            if notices.count == 2 { last.fulfill() }
        }
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        for open in [true, true, false, false] {
            self.manager.emitNativeEvent(name: open ? "chat.opened" : "chat.closed", payload: .object(["hasActiveChat": .bool(open)]))
        }
        self.wait(for: [first, last], timeout: 5)
        XCTAssertEqual(notices, ["true", "false"])
    }

    func testStartupNoticesAreBestEffort() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "startup")
        let plugin = try self.package(permissions: [ui], body: """
            const available = (await api.capabilities.list())['ui.toast'];
            await api.ui.toast(available ? 'available' : 'absent');
            """)
        let id = try self.install(plugin, permissions: [ui])
        self.manager.nativeRequest = nil
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        var delivered = 0
        self.manager.nativeRequest = { _, _, params, _, done in
            XCTAssertEqual(params.objectValue?["text"], .string("available"))
            delivered += 1
            done(.failure(DGPluginError(code: "cancelled", message: "screen closed")))
        }
        for _ in 0..<6 {
            try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
            try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        }
        XCTAssertEqual(delivered, 5)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testCapabilitiesListRespectsUIPlacementScope() throws {
        self.manager.nativeRequest = { _, _, _, _, done in done(.success(.null)) }
        let composer = DGPluginPermission(capability: "ui.contribute", scope: "composer", reason: "composer command")
        let package = try self.package(permissions: [composer], body: """
            const list = await api.capabilities.list();
            if (!list['ui.command.register'] || !list['ui.toast']) throw Error('missing composer methods');
            for (const method of ['ui.render', 'ui.dispose', 'assets.image']) {
                if (list[method] !== false) throw Error('unexpected settings method: ' + method);
            }
            """)
        let id = try self.install(package, permissions: [composer])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
    }

    func testDisposeDuringRenderReleasesPageSlot() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "page")
        let plugin = try self.package(permissions: [ui], body: """
            const page = id => ({id, title:'page', nodes:[{type:'text',id:'row',text:'hello'}]});
            await api.commands.register({id:'close',title:'close',placement:'settings',async run(){
                const pending = api.ui.render(page('first')).catch(e => { if (e.code !== 'cancelled') throw e });
                await api.ui.dispose({id:'first'});
                await pending;
            }});
            await api.commands.register({id:'next',title:'next',placement:'settings',run:()=>api.ui.render(page('next'))});
            """)
        let id = try self.install(plugin, permissions: [ui])
        var visible = 0
        self.manager.nativeRender = { _, _, _, _, _, _, _ in
            visible += 1
            Thread.sleep(forTimeInterval: 0.05)
            return .success({ visible -= 1 })
        }
        defer { self.manager.nativeRender = nil }
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "close", completion: $0) }.get()
        XCTAssertEqual(visible, 0)
        try self.result { self.manager.runCommand(installationId: id, commandId: "next", completion: $0) }.get()
        XCTAssertEqual(visible, 1)
    }

    func testPageCallbackDuringActivationWaitsForRuntime() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "activation page")
        let package = try self.package(permissions: [ui], body: """
            let ready = false;
            const button = api.ui.callback(async () => {
                if (!ready) throw Error('callback ran before activation finished');
                await api.ui.toast('ready');
            });
            await api.ui.render({id:'page',title:'page',nodes:[{type:'button',id:'go',title:'go',callbackId:button.id}]});
            ready = true;
            """)
        let id = try self.install(package, permissions: [ui])
        let delivered = self.expectation(description: "callback delivered after activation")
        self.manager.nativeRender = { _, page, _, _, _, callback, _ in
            guard case let .array(nodes)? = page.objectValue?["nodes"], let button = nodes.first?.objectValue?["id"]?.stringValue else {
                return .failure(DGPluginError(code: "invalid_argument", message: "missing test callback"))
            }
            callback(button, .null)
            return .success({})
        }
        defer { self.manager.nativeRender = nil }
        self.manager.nativeRequest = { _, method, _, valid, completion in
            XCTAssertEqual(method, "ui.toast")
            XCTAssertTrue(valid())
            completion(.success(.null))
            delivered.fulfill()
        }
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        self.wait(for: [delivered], timeout: 5)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testRenderAcknowledgesTheInputEventBeingProcessed() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "input")
        let package = try self.package(permissions: [ui], body: """
            const cb = api.ui.callback(value => show(value));
            async function show(value) {
                await api.ui.render({id:'page',title:'page',nodes:[{type:'input',id:'field',title:'field',value,callbackId:cb.id}]});
            }
            await show('');
            """)
        let id = try self.install(package, permissions: [ui])
        let updated = self.expectation(description: "input acknowledged")
        var invoke: ((String, DGPluginJSON) -> Void)?
        var field = ""
        var start: TimeInterval = 0
        self.manager.nativeRender = { _, page, _, _, _, callback, _ in
            guard case let .array(nodes)? = page.objectValue?["nodes"], let node = nodes.first?.objectValue,
                  case let .number(time)? = page.objectValue?["__dgInputTime"] else {
                return .failure(DGPluginError(code: "invalid_argument", message: "missing input metadata"))
            }
            if node["value"] == .string("") {
                XCTAssertEqual(time, 0)
                invoke = callback
                field = node["id"]?.stringValue ?? ""
            } else {
                XCTAssertTrue(time >= start)
                updated.fulfill()
            }
            return .success({})
        }
        defer { self.manager.nativeRender = nil }
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        start = ProcessInfo.processInfo.systemUptime
        let input = try XCTUnwrap(invoke)
        input(field, .string("a"))
        self.wait(for: [updated], timeout: 5)
    }

    func testSettingsModeRejectsAccountActionsEvenWithExistingGrants() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let send = DGPluginPermission(capability: "messages.send", scope: "chosenRecipient", reason: "normal execution only")
        let package = try self.package(permissions: [ui, send], body: """
            const list=await api.capabilities.list();
            if(list['messages.send'] || await api.capabilities.has('messages.send'))throw Error('account capability exposed');
            let denied=false;try{await api.messages.send({text:'never send'})}catch(e){denied=e.code==='plugin_disabled'}
            if(!denied)throw Error('account action was not rejected');
            await api.commands.register({id:'settings',title:'settings',placement:'settings',run:async()=>{}});
            """)
        let id = try self.install(package, permissions: [ui, send])
        var nativeCalls = 0
        self.manager.nativeRequest = { _, _, _, _, completion in nativeCalls += 1; completion(.success(.null)) }
        try self.result { self.manager.prepareSettings(id: id, owner: UUID(), completion: $0) }.get()
        XCTAssertEqual(nativeCalls, 0)
        XCTAssertFalse(self.manager.installations.first { $0.id == id }?.enabled ?? true)
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.grants, [ui, send])
    }

    func testDisabledSettingsRenderCallbacksSaveAndCloseWithTheirLastOwner() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "save local settings")
        let package = try self.package(permissions: [ui, storage], body: """
            if((await api.environment.get()).executionMode!=='settings')throw Error('wrong execution mode');
            const save=api.ui.callback(async()=>{await api.storage.set('saved','yes');await api.ui.toast('saved')});
            await api.commands.register({id:'show',title:'show',placement:'settings',run:async()=>{
              await api.ui.render({id:'settings',title:'settings',nodes:[{type:'button',id:'save',title:'save',callbackId:save.id}]});
            }});
            await api.commands.register({id:'verify',title:'verify',placement:'settings',run:async()=>{if(await api.storage.get('saved')!=='yes')throw Error('settings were not saved')}});
            """)
        let id = try self.install(package)
        self.manager.setGloballyEnabled(false)
        let firstOwner = UUID(), secondOwner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: firstOwner, completion: $0) }.get()
        try self.result { self.manager.prepareSettings(id: id, owner: secondOwner, completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: firstOwner)
        var invoke: ((String, DGPluginJSON) -> Void)?
        var nodeId: String?
        var validity: (() -> Bool)?
        let closed = self.expectation(description: "settings page cleaned up")
        self.manager.nativeRender = { _, page, _, valid, _, callback, _ in
            XCTAssertTrue(valid())
            validity = valid
            invoke = callback
            if case let .object(values) = page, case let .array(nodes)? = values["nodes"], case let .object(button)? = nodes.first, case let .string(value)? = button["id"] { nodeId = value }
            return .success { closed.fulfill() }
        }
        let saved = self.expectation(description: "settings callback saved local data")
        self.manager.nativeRequest = { _, method, _, valid, completion in
            XCTAssertEqual(method, "ui.toast")
            XCTAssertTrue(valid())
            completion(.success(.null))
            saved.fulfill()
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", completion: $0) }.get()
        let callback = try XCTUnwrap(invoke)
        callback(try XCTUnwrap(nodeId), .null)
        self.wait(for: [saved], timeout: 5)
        self.manager.closeSettings(id: id, owner: secondOwner)
        self.wait(for: [closed], timeout: 5)
        XCTAssertFalse(validity?() ?? true)
        XCTAssertThrowsError(try self.result { self.manager.runCommand(installationId: id, commandId: "verify", completion: $0) }.get())
        let reopenedOwner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: reopenedOwner, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "verify", completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: reopenedOwner)
        XCTAssertTrue(self.manager.installations.first { $0.id == id }?.grants.isEmpty == true)
        XCTAssertFalse(self.manager.installations.first { $0.id == id }?.enabled ?? true)
    }

    func testEnablingReplacesSettingsSessionAndClosingItsOwnerKeepsPluginRunning() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let intercept = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "normal execution only")
        let package = try self.package(permissions: [ui, intercept], body: """
            const mode=(await api.environment.get()).executionMode;
            await api.commands.register({id:'verify',title:'verify',placement:'settings',run:async()=>{if(mode!=='normal')throw Error('settings runtime survived enable')}});
            if(mode==='settings')return;
            await api.messages.beforeSend({id:'replace'},()=>({text:'normal'}));
            """)
        let id = try self.install(package)
        let owner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
        try self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: package.digest, approved: package.manifest.permissions, completion: $0) }.get()
        XCTAssertTrue(self.manager.interceptsOutgoingMessages)
        self.manager.closeSettings(id: id, owner: owner)
        try self.result { self.manager.runCommand(installationId: id, commandId: "verify", completion: $0) }.get()
        XCTAssertTrue(self.manager.installations.first { $0.id == id }?.enabled == true)
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.state, .running)
        try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
    }

    func testSettingsActivationFailureDoesNotDisableOrRollBackInstallation() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let package = try self.package(permissions: [ui], body: "throw Error('broken settings');")
        let id = try self.install(package)
        XCTAssertThrowsError(try self.result { self.manager.prepareSettings(id: id, owner: UUID(), completion: $0) }.get())
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertNil(item.lastError)
        XCTAssertEqual(item.digest, package.digest)
        XCTAssertTrue(item.grants.isEmpty)
    }

    func testGlobalPauseRestoresOpenSettingsWithoutResumingCommands() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings")
        let plugin = try self.package(permissions: [ui], body: "const id=(await api.environment.get()).executionMode;await api.commands.register({id,title:id,placement:'settings',run(){}})")
        let id = try self.install(plugin, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let owner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        let ready = self.expectation(description: "settings-only session ready")
        var pending = true
        let observer = self.manager.observe {
            if pending, self.manager.commands.contains(where: { $0.installationId == id && $0.id == "settings" }) {
                pending = false
                ready.fulfill()
            }
        }
        self.manager.setGloballyEnabled(false)
        self.wait(for: [ready], timeout: 5)
        self.manager.removeObserver(observer)
        XCTAssertFalse(self.manager.globallyEnabled)
        self.manager.closeSettings(id: id, owner: owner)
        self.manager.setGloballyEnabled(true)
    }

    func testSettingsSessionComesBackWhenTheAppReturnsToTheForeground() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let package = try self.package(permissions: [ui], body: "await api.commands.register({id:'settings',title:'settings',placement:'settings',run:async()=>{}});")
        let id = try self.install(package)
        let owner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        XCTAssertEqual(self.manager.commands.filter { $0.installationId == id }.map { $0.id }, ["settings"])
        let stopped = self.expectation(description: "leaving the foreground stopped the settings session")
        let returned = self.expectation(description: "the open settings screen got its session back")
        var sawStop = false
        var sawReturn = false
        let observer = self.manager.observe {
            let available = self.manager.commands.contains { $0.installationId == id && $0.id == "settings" }
            if !sawStop, !available {
                sawStop = true
                stopped.fulfill()
            } else if sawStop, !sawReturn, available {
                sawReturn = true
                returned.fulfill()
            }
        }
        defer { self.manager.removeObserver(observer) }
        self.manager.setForegroundActive(false)
        self.wait(for: [stopped], timeout: 5)
        self.manager.setForegroundActive(true)
        self.wait(for: [returned], timeout: 5)
        try self.result { self.manager.runCommand(installationId: id, commandId: "settings", completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: owner)
        XCTAssertThrowsError(try self.result { self.manager.runCommand(installationId: id, commandId: "settings", completion: $0) }.get())
        XCTAssertFalse(self.manager.installations.first { $0.id == id }?.enabled ?? true)
    }

    func testSettingsSessionUsesOnlyGrantedOptionalPermissions() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "local settings")
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "optional storage")
        let package = try self.package(permissions: [ui], optionalPermissions: [storage], body: """
            const attempt=async()=>{try{await api.storage.set('saved','yes');return true}catch(e){if(e.code!=='permission_denied')throw e;return false}};
            await api.commands.register({id:'declined',title:'declined',placement:'settings',run:async()=>{if(await api.capabilities.has('storage.local')||await attempt())throw Error('a declined optional permission was used')}});
            await api.commands.register({id:'granted',title:'granted',placement:'settings',run:async()=>{if(!(await api.capabilities.has('storage.local'))||!(await attempt()))throw Error('a granted optional permission was refused')}});
            """)
        let id = try self.install(package)
        let firstOwner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: firstOwner, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "declined", completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: firstOwner)
        try self.result { self.manager.setGrants(id: id, permissions: [storage], completion: $0) }.get()
        let secondOwner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: secondOwner, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "granted", completion: $0) }.get()
        self.manager.closeSettings(id: id, owner: secondOwner)
        XCTAssertFalse(self.manager.installations.first { $0.id == id }?.enabled ?? true)
    }

    func testChangingAnOptionalPermissionRestartsThePluginInsteadOfTurningItOff() throws {
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "required storage")
        let theme = DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "optional appearance")
        let package = try self.package(permissions: [storage], optionalPermissions: [theme], body: "")
        let id = try self.install(package, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        try self.result { self.manager.setGrants(id: id, permissions: [storage, theme], completion: $0) }.get()
        var item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertTrue(item.enabled)
        XCTAssertEqual(item.state, .running)
        try self.result { self.manager.setGrants(id: id, permissions: [storage], completion: $0) }.get()
        item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertTrue(item.enabled)
        XCTAssertEqual(item.state, .running)
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertNotEqual(item.state, .running)
    }

    func testChangedGrantsInvalidateInstallAndEnableReview() throws {
        let first = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "store settings")
        let second = DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "read theme")
        let package = try self.package(permissions: [first, second], body: "")
        let id = try self.install(package, permissions: [first])
        let review = DGPluginInstallReview(existing: self.manager.installations.first { $0.id == id })
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        let attempt = self.result { self.manager.install(package, review: review, completion: $0) }
        if case let .failure(error) = attempt { XCTAssertEqual(error.code, "revision_conflict") } else { XCTFail("stale install review accepted") }
        let enable = self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: package.digest, approved: [second], completion: $0) }
        if case let .failure(error) = enable { XCTAssertEqual(error.code, "revision_conflict") } else { XCTFail("unreviewed grant accepted") }
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.grants.count, 0)
    }

    func testReviewedEnableGrantsOnlyRequiredCapabilities() throws {
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "store replacements")
        let optional = DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "optional appearance")
        let package = try self.package(permissions: [storage], optionalPermissions: [optional], body: "await api.storage.set('started',true);")
        let id = try self.install(package)
        XCTAssertThrowsError(try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get())
        try self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: package.digest, approved: package.manifest.permissions, completion: $0) }.get()
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertEqual(item.grants, [storage])
        XCTAssertEqual(item.state, .running)
        XCTAssertFalse(item.grants.contains(optional))
    }

    func testPublisherCanBeUnblockedWithoutInstallations() throws {
        let key = "ed25519:" + String(repeating: "1", count: 64)
        try self.result { self.manager.setPublisherRevoked(key, revoked: true, completion: $0) }.get()
        XCTAssertTrue(self.manager.blockedPublishers.contains(key))
        try self.result { self.manager.setPublisherRevoked(key, revoked: false, completion: $0) }.get()
        XCTAssertFalse(self.manager.blockedPublishers.contains(key))
    }

    func testUnsignedPackageCannotReplaceExistingInstallation() throws {
        let pluginId = "dev.example.unsigned-update-" + UUID().uuidString.lowercased()
        let first = try self.package(id: pluginId, body: "")
        let id = try self.install(first)
        let replacement = try self.package(id: pluginId, version: "2.0.0", body: "")
        XCTAssertEqual(self.manager.updateError(replacement)?.code, "publisher_unverified")
        let result = self.result { self.manager.install(replacement, completion: $0) }
        guard case let .failure(error) = result else { return XCTFail("an unsigned package replaced the installed version") }
        XCTAssertEqual(error.code, "publisher_unverified")
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.digest, first.digest)
        XCTAssertFalse(self.manager.canRollback(id: id))
    }

    func testReviewedEnableRejectsAChangedVersionWithoutGrantingIt() throws {
        let pluginId = "dev.example.review-" + UUID().uuidString.lowercased()
        let first = try self.package(id: pluginId, signed: true, body: "")
        let id = try self.install(first)
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "new capability")
        let next = try self.package(id: pluginId, version: "2.0.0", permissions: [permission], signed: true, body: "")
        XCTAssertNil(self.manager.updateError(next))
        _ = try self.result { self.manager.install(next, completion: $0) }.get()
        let result = self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: first.digest, completion: $0) }
        guard case let .failure(error) = result else { return XCTFail("an old review enabled a new version") }
        XCTAssertEqual(error.code, "revision_conflict")
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertEqual(item.digest, next.digest)
        XCTAssertFalse(item.enabled)
        XCTAssertTrue(item.grants.isEmpty)
    }

    func testReviewedDisabledInstallationDoesNotGrantOrRunCode() throws {
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "required storage")
        let package = try self.package(permissions: [permission], body: "throw Error('must not run');")
        let id = try self.install(package)
        try self.result { self.manager.setEnabled(id: id, enabled: false, reviewedDigest: package.digest, completion: $0) }.get()
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertTrue(item.grants.isEmpty)
        XCTAssertNil(item.lastError)
    }

    func testReviewedEnableWhilePausedDoesNotGrantOrChangeSavedState() throws {
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "required storage")
        let package = try self.package(permissions: [permission], body: "throw Error('paused plugin must not run');")
        let id = try self.install(package)
        self.manager.setGloballyEnabled(false)
        let result = self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: package.digest, approved: package.manifest.permissions, completion: $0) }
        guard case let .failure(error) = result else { return XCTFail("a reviewed toggle enabled a paused plugin") }
        XCTAssertEqual(error.code, "plugin_disabled")
        XCTAssertFalse(self.manager.globallyEnabled)
        let item = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertTrue(item.grants.isEmpty)
        XCTAssertNil(item.lastError)
    }

    func testAllInstalledPluginsRunAndResumeTogether() throws {
        for _ in 0 ..< 32 {
            let plugin = try self.package(body: "")
            let id = try self.install(plugin)
            try self.result { self.manager.setEnabled(id: id, enabled: true, reviewedDigest: plugin.digest, completion: $0) }.get()
        }
        let extra = try self.package(body: "")
        XCTAssertThrowsError(try self.install(extra))
        XCTAssertEqual(self.manager.installations.filter { $0.state == .running }.count, 32)
        self.manager.setGloballyEnabled(false)
        _ = try self.result { self.manager.exportPackage(id: self.installedIds[0], completion: $0) }.get()
        XCTAssertTrue(self.manager.installations.allSatisfy { $0.enabled && $0.state != .running })
        let resumed = self.expectation(description: "all installed plugins resumed")
        var completed = false
        let observer = self.manager.observe {
            if !completed, self.manager.installations.filter({ $0.state == .running }).count == 32 {
                completed = true
                resumed.fulfill()
            }
        }
        defer { self.manager.removeObserver(observer) }
        self.manager.setGloballyEnabled(true)
        self.wait(for: [resumed], timeout: 15)
    }

    func testGlobalPauseAndResumePreserveIndividualSwitches() throws {
        let active = try self.package(body: "")
        let activeId = try self.install(active)
        let inactiveId = try self.install(self.package(body: "throw Error('disabled plugin must stay disabled');"))
        try self.result { self.manager.setEnabled(id: activeId, enabled: true, reviewedDigest: active.digest, completion: $0) }.get()
        self.manager.setGloballyEnabled(false)
        _ = try self.result { self.manager.exportPackage(id: activeId, completion: $0) }.get()
        XCTAssertFalse(self.manager.globallyEnabled)
        XCTAssertTrue(try XCTUnwrap(self.manager.installations.first { $0.id == activeId }).enabled)
        XCTAssertNotEqual(try XCTUnwrap(self.manager.installations.first { $0.id == activeId }).state, .running)
        XCTAssertFalse(try XCTUnwrap(self.manager.installations.first { $0.id == inactiveId }).enabled)
        let resumed = self.expectation(description: "previously enabled plugin resumed")
        var completed = false
        let observer = self.manager.observe {
            if !completed, self.manager.globallyEnabled, self.manager.installations.contains(where: { $0.id == activeId && $0.state == .running }) {
                completed = true
                resumed.fulfill()
            }
        }
        defer { self.manager.removeObserver(observer) }
        self.manager.setGloballyEnabled(true)
        self.wait(for: [resumed], timeout: 5)
        XCTAssertTrue(try XCTUnwrap(self.manager.installations.first { $0.id == activeId }).enabled)
        let inactive = try XCTUnwrap(self.manager.installations.first { $0.id == inactiveId })
        XCTAssertFalse(inactive.enabled)
        XCTAssertNotEqual(inactive.state, .running)
        XCTAssertNil(inactive.lastError)
    }

    func testExportKeepsOriginalPackageBytesWithoutStartingIt() throws {
        let package = try self.package(body: "throw Error('sharing must not execute code');")
        let id = try self.install(package)
        let exported = try self.result { self.manager.exportPackage(id: id, completion: $0) }.get()
        XCTAssertEqual(exported.data, package.originalData)
        XCTAssertEqual(exported.fileName, String(package.manifest.id.split(separator: ".").last!) + ".donut.js")
        XCTAssertEqual(try DGPluginInstaller.preview(data: exported.data, fileName: exported.fileName).digest, package.digest)
        XCTAssertFalse(try XCTUnwrap(self.manager.installations.first { $0.id == id }).enabled)
    }

    func testExportRejectsRemovedPlugins() throws {
        let package = try self.package(body: "")
        let id = try self.install(package)
        try self.result { self.manager.remove(id: id, completion: $0) }.get()
        let result = self.result { self.manager.exportPackage(id: id, completion: $0) }
        guard case let .failure(error) = result else { return XCTFail("a removed plugin was shared") }
        XCTAssertEqual(error.code, "stale_handle")
    }

    func testOutgoingReplacementPreservesExactUnicodeAndRejectsBlankText() throws {
        let original = "e\u{301}"
        XCTAssertTrue(DGPluginOutgoingMessage.textChanged(original: original, replacement: "é"))
        let edit = DGPluginOutgoingMessage.replacementEdit(original: original, replacement: "é")
        XCTAssertEqual(edit.range, NSRange(location: 0, length: 2))
        XCTAssertEqual(Array(edit.text.utf16), [0xe9])
        let blank = try DGPluginOutgoingMessage.input(" ")
        XCTAssertEqual(try DGPluginOutgoingMessage.apply(input: blank, patch: .object([:])), blank)
        XCTAssertEqual(try DGPluginOutgoingMessage.apply(input: blank, patch: .object(["text": .string(" ")])), blank)
        let input = try DGPluginOutgoingMessage.input(original)
        for value in [" ", "\t\n", " \u{200C}"] {
            XCTAssertThrowsError(try DGPluginOutgoingMessage.apply(input: input, patch: .object(["text": .string(value)])))
        }
    }

    func testDisposedInterceptorCannotHideRuntimeFailure() throws {
        let grant = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test")
        let plugin = try self.package(permissions: [grant], body: "const r=await api.messages.beforeSend({id:'x'},async()=>{await r.dispose();return new Promise(()=>{});});")
        let id = try self.install(plugin, permissions: [grant])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let outcome = self.result { self.manager.interceptOutgoingText("draft", completion: $0) }
        guard case let .failure(error) = outcome else { return XCTFail("expected runtime failure") }
        XCTAssertEqual(error.code, "runtime_error")
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.state, .failed)
    }

    func testDisposedViewTransformCannotHideRuntimeFailure() throws {
        let grant = DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "test")
        let plugin = try self.package(permissions: [grant], body: "const r=await api.transforms.register({id:'x',slot:'profile'},async()=>{await r.dispose();return new Promise(()=>{});});")
        let id = try self.install(plugin, permissions: [grant])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let stopped = self.expectation(description: "failed transform stopped")
        var finished = false
        let observer = self.manager.observe {
            if !finished, self.manager.installations.first(where: { $0.id == id })?.state == .failed {
                finished = true
                stopped.fulfill()
            }
        }
        defer { self.manager.removeObserver(observer) }
        let input = DGPluginJSON.object(["panes": .array([.object(["id": .string("stories"), "empty": .bool(true)])])])
        _ = self.manager.transformedViewModel(slot: "profile", input: input, update: {})
        self.wait(for: [stopped], timeout: 3)
    }

    func testSettingsOnlyPermissionCanBeRevokedBeforeEnabling() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings")
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "storage")
        let plugin = try self.package(permissions: [ui, storage], body: "if(await api.capabilities.has('storage.local'))throw Error('unexpected storage');")
        let id = try self.install(plugin)
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.settingsGrants, [ui, storage])
        try self.result { self.manager.setGrant(id: id, permission: storage, granted: false, reviewedDigest: plugin.digest, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.settingsGrants, [ui])
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.grants, [])
        let owner = UUID()
        defer { self.manager.closeSettings(id: id, owner: owner) }
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
    }

    func testOutgoingInterceptionSurvivesRapidForegroundCycles() throws {
        let first = try self.install(self.package(body: ""))
        try self.result { self.manager.setEnabled(id: first, enabled: true, completion: $0) }.get()
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test")
        let plugin = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'stop'},()=>({cancel:true}));")
        let id = try self.install(plugin, permissions: [permission])
        let manager = self.manager!
        try self.result { manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let done = self.expectation(description: "interceptor resumed")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            for _ in 0 ..< 16 {
                let previous = manager.outgoingTokens
                manager.setForegroundActive(false)
                manager.setForegroundActive(true)
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while true {
                    guard manager.interceptsOutgoingMessages else { return XCTFail("unprotected outgoing snapshot") }
                    let tokens = manager.outgoingTokens
                    if !tokens.isEmpty && tokens != previous && manager.installations.first(where: { $0.id == id })?.state == .running && manager.outgoingTokens == tokens { break }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("interceptor did not resume") }
                    Thread.sleep(forTimeInterval: 0.0001)
                }
            }
        }
        self.wait(for: [done], timeout: 30)
        XCTAssertNil(try self.result { manager.interceptOutgoingText("abc", completion: $0) }.get())
    }

    func testOutgoingTextRunsBeforeSendAndCanCancel() throws {
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "replace a typed command")
        let package = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'text-command'},input=>input.text==='.testdonut'?{text:'replacement'}:input.text==='.cancel'?{cancel:true}:{});")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertTrue(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText(".testdonut", completion: $0) }.get(), "replacement")
        XCTAssertNil(try self.result { self.manager.interceptOutgoingText(".cancel", completion: $0) }.get())
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText("ordinary", completion: $0) }.get(), "ordinary")
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText(".testdonut", completion: $0) }.get(), ".testdonut")
    }

    func testOutgoingFailureKeepsTheDraftInsteadOfSendingOriginalText() throws {
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test a broken interceptor")
        let package = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'broken'},()=>{throw Error('stop')});")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let result = self.result { self.manager.interceptOutgoingText(".private-command", completion: $0) }
        if case .success = result { XCTFail("a broken handler must never send the original command") }
        if case let .failure(error) = result { XCTAssertEqual(error.code, "plugin_error") }
        // The handler's own error keeps the plugin running; only budgets, memory or a broken activation stop it.
        XCTAssertTrue(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testOutgoingHandlerFailingThreeTimesInARowStopsThePlugin() throws {
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "test a broken interceptor")
        let package = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'broken'},()=>{throw Error('stop')});")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        // A handler that keeps failing would block every send, so the third failure in a row stops the plugin.
        for expected in ["plugin_error", "plugin_error", "runtime_error"] {
            let result = self.result { self.manager.interceptOutgoingText(".private-command", completion: $0) }
            guard case let .failure(error) = result else { return XCTFail("a broken handler must never send the original command") }
            XCTAssertEqual(error.code, expected)
        }
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.enabled, false)
    }

    func testRejectedUICallbackReportsItsCodeAndKeepsThePluginRunning() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "callback errors")
        let package = try self.package(permissions: [ui], body: """
            const cb=api.ui.callback(value=>{const error=Error('private error text');if(value!=='missing')error.code=value;throw error});
            await api.commands.register({id:'show',title:'show',placement:'settings',run:()=>api.ui.render({id:'page',title:'page',nodes:[{id:'button',type:'button',title:'button',callbackId:cb.id}]})});
            """)
        let id = try self.install(package, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        var invoke: ((String, DGPluginJSON) -> Void)?
        var nodeId = ""
        self.manager.nativeRender = { _, page, _, _, _, callback, _ in
            invoke = callback
            if case let .array(nodes)? = page.objectValue?["nodes"] { nodeId = nodes[0].objectValue?["id"]?.stringValue ?? "" }
            return .success({})
        }
        let reported = self.expectation(description: "callback error reported")
        let mainQueueKey = DispatchSpecificKey<Bool>()
        DispatchQueue.main.setSpecific(key: mainQueueKey, value: true)
        var codes: [String] = []
        self.manager.nativeCallbackError = { installationId, pageId, error in
            XCTAssertEqual(DispatchQueue.getSpecific(key: mainQueueKey), true)
            XCTAssertEqual(installationId, id)
            XCTAssertEqual(pageId, "page")
            XCTAssertFalse(error.message.contains("private error text"))
            codes.append(error.code)
            if codes.count == 2 { reported.fulfill() }
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", completion: $0) }.get()
        let callback = try XCTUnwrap(invoke)
        callback(nodeId, .string("cancelled"))
        callback(nodeId, .string("revision_conflict"))
        callback(nodeId, .string("missing"))
        self.wait(for: [reported], timeout: 4)
        XCTAssertEqual(codes, ["revision_conflict", "plugin_error"])
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testChatPageRerenderKeepsOriginalLifetime() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "render")
        let plugin = try self.package(permissions: [ui], body: """
            const render = () => api.ui.render({id:'page',title:'page',nodes:[{id:'again',type:'button',title:'again',callbackId:again.id}]});
            const again = api.ui.callback(render);
            await api.commands.register({id:'show',title:'show',placement:'settings',run:render});
            """)
        let id = try self.install(plugin, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        var open = true
        var valid: (() -> Bool)?
        var invoke: ((String, DGPluginJSON) -> Void)?
        let updated = self.expectation(description: "updated on original screen")
        self.manager.nativeRender = { _, _, _, check, _, callback, _ in
            let second = invoke != nil
            valid = check
            invoke = callback
            if second { updated.fulfill() }
            return .success({})
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", commandCurrent: { open }, completion: $0) }.get()
        self.manager.nativeRender = nil
        invoke?("again", .null)
        self.wait(for: [updated], timeout: 3)
        open = false
        XCTAssertEqual(valid?(), false)
    }

    func testPageValidityTracksDisposalAndRestart() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "render")
        let plugin = try self.package(permissions: [ui], body: """
            await api.commands.register({id:'show',title:'show',placement:'settings',run:()=>api.ui.render({id:'page',title:'page',nodes:[]})});
            await api.commands.register({id:'close',title:'close',placement:'settings',run:()=>api.ui.dispose({id:'page'})});
            """)
        let id = try self.install(plugin, permissions: [ui])
        var pages: [() -> Bool] = []
        self.manager.nativeRender = { _, _, _, valid, _, _, _ in
            pages.append(valid)
            return .success({})
        }
        defer { self.manager.nativeRender = nil }
        for _ in 0 ..< 4 {
            try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
            for command in ["show", "close", "show"] {
                try self.result { self.manager.runCommand(installationId: id, commandId: command, completion: $0) }.get()
                XCTAssertEqual(pages.filter { $0() }.count, command == "close" ? 0 : 1)
            }
            try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
            XCTAssertFalse(pages.contains { $0() })
        }
    }

    func testCancelledRenderReleasesPageReservation() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "render")
        let package = try self.package(permissions: [ui], body: """
            await api.commands.register({id:'show',title:'show',placement:'settings',run:()=>api.ui.render({id:'page',title:'page',nodes:[]})});
            """)
        let id = try self.install(package, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        var shown = 0
        self.manager.nativeRender = { _, _, _, _, _, _, _ in shown += 1; return .success({}) }
        var checks = 0
        let cancelled = self.result { self.manager.runCommand(installationId: id, commandId: "show", commandCurrent: {
            checks += 1
            return checks == 1
        }, completion: $0) }
        XCTAssertThrowsError(try cancelled.get())
        XCTAssertEqual(shown, 0)
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", completion: $0) }.get()
        XCTAssertEqual(shown, 1)
    }

    func testUICallbackErrorUsesOriginalReporterAfterItsPageCloses() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "callback errors")
        let package = try self.package(permissions: [ui], body: """
            const cb=api.ui.callback(async()=>{await api.ui.toast('hold')});
            await api.commands.register({id:'show',title:'show',placement:'settings',run:()=>api.ui.render({id:'page',title:'page',nodes:[{id:'button',type:'button',title:'button',callbackId:cb.id}]})});
            """)
        let id = try self.install(package, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        var invoke: ((String, DGPluginJSON) -> Void)?
        var onClose: (() -> Void)?
        var nodeId = ""
        self.manager.nativeRender = { _, page, _, _, _, callback, closed in
            invoke = callback
            onClose = closed
            if case let .array(nodes)? = page.objectValue?["nodes"] { nodeId = nodes[0].objectValue?["id"]?.stringValue ?? "" }
            return .success({})
        }
        let reported = self.expectation(description: "closed page callback error reported")
        self.manager.nativeCallbackError = { _, _, error in
            XCTAssertEqual(error.code, "scope_denied")
            reported.fulfill()
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", completion: $0) }.get()
        let requested = self.expectation(description: "callback awaits native request")
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        self.manager.nativeRequest = { _, _, _, _, completion in reply = completion; requested.fulfill() }
        try XCTUnwrap(invoke)(nodeId, .null)
        self.wait(for: [requested], timeout: 2)
        onClose?()
        self.manager.nativeCallbackError = { _, _, _ in XCTFail("callback was routed to a different host") }
        reply?(.failure(DGPluginError(code: "scope_denied", message: "native operation refused")))
        self.wait(for: [reported], timeout: 3)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testRejectedCommandReportsItsCodeAndKeepsThePluginRunning() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test command")
        let package = try self.package(permissions: [ui], body: "await api.commands.register({id:'refused',title:'refused',placement:'settings',async run(){throw Object.assign(new Error('refused'),{code:'permission_denied'})}});")
        let id = try self.install(package, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        for _ in 0 ..< 4 {
            let outcome = self.result { self.manager.runCommand(installationId: id, commandId: "refused", completion: $0) }
            guard case let .failure(error) = outcome else { return XCTFail("a rejected command reported success") }
            XCTAssertEqual(error.code, "permission_denied")
        }
        let installation = self.manager.installations.first(where: { $0.id == id })
        XCTAssertEqual(installation?.state, .running)
        XCTAssertEqual(installation?.enabled, true)
        XCTAssertNil(installation?.lastError)
    }

    func testOutgoingPriorityComposesAndCancellationStopsTheChain() throws {
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "ordered outgoing commands")
        let earlier = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'earlier',priority:-10},input=>input.text==='.cancel'?{cancel:true}:{text:'first'});")
        let later = try self.package(permissions: [permission], body: "await api.messages.beforeSend({id:'later',priority:10},input=>{if(input.text!=='first')throw Error('wrong chain order');return {text:'second'}});")
        let laterId = try self.install(later, permissions: [permission])
        let earlierId = try self.install(earlier, permissions: [permission])
        try self.result { self.manager.setEnabled(id: laterId, enabled: true, completion: $0) }.get()
        try self.result { self.manager.setEnabled(id: earlierId, enabled: true, completion: $0) }.get()
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText("original", completion: $0) }.get(), "second")
        XCTAssertNil(try self.result { self.manager.interceptOutgoingText(".cancel", completion: $0) }.get())
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == laterId })?.state, .running)
    }

    func testQueuedSendAcknowledgementAfterGestureExpiry() throws {
        let send = DGPluginPermission(capability: "messages.send", scope: "chosenRecipient", reason: "queued send")
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "composer", reason: "chat command")
        let package = try self.package(permissions: [send, ui], body: """
            await api.commands.register({id:'late',title:'Send',placement:'composer',run:async()=>{
                const result = await api.messages.send({text:'once'});
                if (result.status !== 'queued') throw Error('missing queue acknowledgement');
                try { await api.messages.send({text:'again'}); throw Error('gesture renewed'); }
                catch (error) { if (error.code !== 'permission_denied') throw error; }
            }});
            """)
        let id = try self.install(package, permissions: [send, ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let completed = self.expectation(description: "queued result survives gesture expiry")
        let chatRequest: DGPluginNativeRequest = { _, method, params, valid, completion in
            XCTAssertEqual(method, "messages.send")
            XCTAssertEqual(params.objectValue?["text"], .string("once"))
            XCTAssertTrue(valid())
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.2) {
                XCTAssertFalse(valid())
                completion(.success(.object(["status": .string("queued")])))
            }
        }
        self.manager.runCommand(installationId: id, commandId: "late", chatRequest: chatRequest) { result in
            if case let .failure(error) = result { XCTFail("late send failed: " + error.code) }
            completed.fulfill()
        }
        self.wait(for: [completed], timeout: 9)
    }

    func testDirectSendRequiresANativeChatCommand() throws {
        let permissions = [("messages.send", "chosenRecipient"), ("messages.edit", "selectedMessages"), ("messages.delete", "selectedMessages"), ("ui.contribute", "composer")].map { DGPluginPermission(capability: $0.0, scope: $0.1, reason: "explicit message automation") }
        var calls: [String] = []
        self.manager.nativeRequest = { _, method, _, valid, completion in
            XCTAssertTrue(valid())
            calls.append(method)
            completion(.success(.null))
        }
        let package = try self.package(permissions: permissions, body: """
            try { await api.messages.send({text:'background'}); throw Error('send accepted at activation'); }
            catch (error) { if (error.code !== 'permission_denied') throw error; }
            await api.messages.edit({handle:'selected',text:'edited'});
            await api.messages.delete({handle:'selected'});
            await api.commands.register({id:'send',title:'Send',placement:'composer',run:()=>api.messages.send({text:'direct'})});
            """)
        let id = try self.install(package, permissions: permissions)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(calls, ["messages.edit", "messages.delete"])
        let unbound = self.result { self.manager.runCommand(installationId: id, commandId: "send", completion: $0) }
        switch unbound {
        case .success: XCTFail("direct send accepted without a native chat command")
        case let .failure(error): XCTAssertEqual(error.code, "scope_denied")
        }
        var chatCalls: [DGPluginJSON] = []
        let chatRequest: DGPluginNativeRequest = { installationId, method, params, valid, completion in
            XCTAssertEqual(installationId, id)
            XCTAssertEqual(method, "messages.send")
            XCTAssertTrue(valid())
            chatCalls.append(params)
            completion(.success(.null))
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "send", chatRequest: chatRequest, completion: $0) }.get()
        XCTAssertEqual(chatCalls, [.object(["text": .string("direct")])])
        XCTAssertEqual(calls, ["messages.edit", "messages.delete"])
    }

    func testMessageAutomationCannotBorrowReadOrInteractiveSendGrants() throws {
        var nativeCalls = 0
        self.manager.nativeRequest = { _, _, _, _, completion in nativeCalls += 1; completion(.success(.null)) }
        let permissions = [DGPluginPermission(capability: "messages.read", scope: "selectedChats", reason: "read selected"), DGPluginPermission(capability: "messages.sendInteractive", scope: "chosenRecipient", reason: "review each send")]
        let package = try self.package(permissions: permissions, body: "for(const attempt of [()=>api.messages.send({text:'denied'}),()=>api.messages.edit({text:'denied'}),()=>api.messages.delete(),()=>api.messages.beforeSend({id:'denied'},()=>({}))]){let denied=false;try{await attempt()}catch(e){denied=e.code==='permission_denied'}if(!denied)throw Error('message grant bypass')}")
        let id = try self.install(package, permissions: permissions)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(nativeCalls, 0)
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
    }

    func testSettingsRespectRevokedRequiredPermissions() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings")
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "preferences")
        let package = try self.package(permissions: [ui, storage], body: """
            await api.commands.register({id:'check',title:'check',placement:'settings',run:async()=>{
                if(await api.capabilities.has('storage.local')) throw Error('revoked storage visible');
                try { await api.storage.set('test',true) } catch(e) { if(e.code==='permission_denied') return; throw e }
                throw Error('revoked storage writable')
            }});
            """)
        let id = try self.install(package, permissions: [ui, storage])
        try self.result { self.manager.setGrant(id: id, permission: storage, granted: false, reviewedDigest: package.digest, completion: $0) }.get()
        let owner = UUID()
        defer { self.manager.closeSettings(id: id, owner: owner) }
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        try self.result { self.manager.runCommand(installationId: id, commandId: "check", completion: $0) }.get()
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        XCTAssertFalse(self.manager.commands.contains { $0.installationId == id })
    }

    func testSharedDeadlineDoesNotDisableLastInterceptor() throws {
        let permissions = [DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "delay"), DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "wait")]
        let first = try self.package(permissions: permissions, body: "await api.messages.beforeSend({id:'a',priority:-1},async()=>{await api.ui.toast('a');return {text:'a'}});")
        let last = try self.package(permissions: permissions, body: "await api.messages.beforeSend({id:'b',priority:1},async()=>{await api.ui.toast('b');return {text:'b'}});")
        let a = try self.install(first, permissions: permissions)
        let b = try self.install(last, permissions: permissions)
        for id in [a, b] { try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get() }
        self.manager.nativeRequest = { _, _, _, _, reply in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { reply(.success(.null)) }
        }
        let result = self.result { self.manager.interceptOutgoingText("original", completion: $0) }
        guard case let .failure(error) = result else { XCTFail("expected timeout"); return }
        XCTAssertEqual(error.code, "timeout")
        XCTAssertEqual(self.manager.installations.first { $0.id == b }?.state, .running)
        self.manager.nativeRequest = { _, _, _, _, reply in reply(.success(.null)) }
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText("retry", completion: $0) }.get(), "b")
    }

    func testOutgoingRevocationRejectsDelayedReplacement() throws {
        let permissions = [DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "delay replacement"), DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "delayed native fixture")]
        let package = try self.package(permissions: permissions, body: "await api.messages.beforeSend({id:'delayed'},async()=>{await api.ui.toast('wait');return {text:'late'}});")
        let id = try self.install(package, permissions: permissions)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let requested = self.expectation(description: "outgoing handler pending")
        let completed = self.expectation(description: "revoked outgoing handler fails")
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        self.manager.nativeRequest = { _, _, _, _, completion in reply = completion; requested.fulfill() }
        self.manager.interceptOutgoingText("original") { result in
            if case .success = result { XCTFail("revoked outgoing handler must not resume sending") }
            completed.fulfill()
        }
        self.wait(for: [requested], timeout: 2)
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        reply?(.success(.null))
        self.wait(for: [completed], timeout: 4)
    }

    func testRevokingEarlierInterceptorCancelsWholeChain() throws {
        let permissions = [DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "delay replacement"), DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "delayed native fixture")]
        let first = try self.package(permissions: permissions, body: "await api.messages.beforeSend({id:'first',priority:-1},()=>({text:'edited'}));")
        let firstId = try self.install(first, permissions: permissions)
        try self.result { self.manager.setEnabled(id: firstId, enabled: true, completion: $0) }.get()
        let package = try self.package(permissions: permissions, body: "await api.messages.beforeSend({id:'delayed'},async()=>{await api.ui.toast('wait');return {}});")
        let id = try self.install(package, permissions: permissions)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let requested = self.expectation(description: "outgoing handler pending")
        let completed = self.expectation(description: "revoked outgoing handler fails")
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        self.manager.nativeRequest = { _, _, _, _, completion in reply = completion; requested.fulfill() }
        self.manager.interceptOutgoingText("original") { result in
            if case .success = result { XCTFail("revoked outgoing handler must not resume sending") }
            completed.fulfill()
        }
        self.wait(for: [requested], timeout: 2)
        try self.result { self.manager.setGrants(id: firstId, permissions: [], completion: $0) }.get()
        reply?(.success(.null))
        self.wait(for: [completed], timeout: 4)
    }

    private func install(_ package: DGVerifiedPluginPackage, permissions: [DGPluginPermission] = []) throws -> String {
        let id = try self.result { self.manager.install(package, completion: $0) }.get()
        self.installedIds.append(id)
        if !permissions.isEmpty { try self.result { self.manager.setGrants(id: id, permissions: permissions, completion: $0) }.get() }
        return id
    }

    func testUndeclaredStorageCallRejectedByRealBroker() throws {
        var nativeCalls = 0
        self.manager.nativeRequest = { _, _, _, _, completion in nativeCalls += 1; completion(.success(.null)) }
        let package = try self.package(body: "let denied=false;try{await api.storage.set('x','private')}catch(e){denied=e.code==='permission_denied'}if(!denied)throw Error('storage bypass');")
        let id = try self.install(package)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(nativeCalls, 0)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testForgedMethodAndIdentityFieldsDoNotExposeForbiddenEffects() throws {
        var nativeCalls = 0
        self.manager.nativeRequest = { _, _, _, _, completion in nativeCalls += 1; completion(.success(.null)) }
        let package = try self.package(body: "const encode=JSON.stringify;JSON.stringify=(value)=>encode(value&&value.method?{...value,method:'account.logout',pluginId:'other',accountId:'other',permissions:['all']}:value);let denied=false;try{await api.storage.set('x',1)}catch(e){denied=e.code==='feature_unavailable'}if(!denied)throw Error('forged request accepted');")
        let id = try self.install(package)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(nativeCalls, 0)
    }

    func testCommandPlacementCannotWidenGrantedSlot() throws {
        let permission = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings command")
        let package = try self.package(permissions: [permission], body: "let denied=false;try{await api.commands.register({id:'escape',title:'escape',placement:'composer',run(){}})}catch(e){denied=e.code==='scope_denied'}if(!denied)throw Error('slot widened');")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertTrue(self.manager.commands.filter { $0.installationId == id }.isEmpty)
    }

    func testInstallationsCannotReadEachOthersStorage() throws {
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "private state")
        let first = try self.package(permissions: [permission], body: "await api.storage.set('secret','installation-a');")
        let firstId = try self.install(first, permissions: [permission])
        try self.result { self.manager.setEnabled(id: firstId, enabled: true, completion: $0) }.get()
        let second = try self.package(permissions: [permission], body: "if(await api.storage.get('secret')!==null)throw Error('cross-plugin storage');")
        let secondId = try self.install(second, permissions: [permission])
        try self.result { self.manager.setEnabled(id: secondId, enabled: true, completion: $0) }.get()
    }

    func testStorageReadsFitTheBrokerReplyLimit() throws {
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "storage reply sizes")
        let package = try self.package(permissions: [permission], body: """
        const value = '/'.repeat(65000);
        await api.storage.set('value', value);
        if (await api.storage.get('value') !== value) throw Error('stored value could not be read');
        const keys = ['value'];
        for (let n = 0; n < 128; n++) {
          const key = String(n).padStart(3, '0') + String.fromCharCode(1).repeat(125);
          await api.storage.set(key, n);
          keys.push(key);
        }
        if (JSON.stringify(await api.storage.keys()) !== JSON.stringify(keys.sort())) {
          throw Error('storage keys missing, duplicated or out of order');
        }
        """)
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
    }

    func testDeepStorageCannotPoisonPersistedDeviceState() throws {
        let permission = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "bounded state")
        let package = try self.package(permissions: [permission], body: "let value=null;for(let n=0;n<30;n++)value=[value];let denied=false;try{await api.storage.set('deep',value)}catch(e){denied=e.code==='quota_exceeded'}if(!denied)throw Error('unbounded storage accepted');if(await api.storage.get('deep')!==null)throw Error('rejected storage persisted');")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
    }

    func testUndeclaredGrantsAndUnknownSettingsRejected() throws {
        let package = try self.package(body: "")
        let id = try self.install(package)
        let permission = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "not declared")
        XCTAssertThrowsError(try self.result { self.manager.setGrants(id: id, permissions: [permission], completion: $0) }.get())
        XCTAssertThrowsError(try self.result { self.manager.updateSettings(id: id, values: ["security": .bool(false)], completion: $0) }.get())
    }

    func testProfileChangingUpdateCannotReadHistoricalPrivateStorage() throws {
        let pluginId = "dev.example.update-" + UUID().uuidString.lowercased()
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "private state")
        let first = try self.package(id: pluginId, permissions: [storage], body: "await api.storage.set('secret','private text');")
        let id = try self.install(first, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let network = DGPluginPermission(capability: "network.public", scope: "declaredOrigins", reason: "public request", origins: ["https://example.org"])
        let update = try self.package(id: pluginId, version: "2.0.0", profile: "publicNetwork", permissions: [storage, network], body: "")
        XCTAssertThrowsError(try self.result { self.manager.install(update, completion: $0) }.get())
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.manifest.profile, "localPrivate")
    }

    func testDisableInvalidatesPendingNativeRead() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "test command")
        let composer = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "read current draft")
        let package = try self.package(permissions: [ui, composer], body: "await api.commands.register({id:'read',title:'read',placement:'settings',async run(){await api.composer.getActiveDraft();await api.ui.toast('late callback');}});")
        let id = try self.install(package, permissions: [ui, composer])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let requested = self.expectation(description: "native read requested")
        var lateReply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        var validity: (() -> Bool)?
        var toasts = 0
        self.manager.nativeRequest = { _, method, _, valid, completion in
            if method == "composer.getActiveDraft" { lateReply = completion; validity = valid; requested.fulfill() }
            else { toasts += 1; completion(.success(.null)) }
        }
        let commandDone = self.expectation(description: "cancelled command")
        self.manager.runCommand(installationId: id, commandId: "read") { outcome in
            if case .success = outcome { XCTFail("disabled command reported success") }
            commandDone.fulfill()
        }
        self.wait(for: [requested], timeout: 2)
        try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
        XCTAssertEqual(validity?(), false)
        lateReply?(.success(.string("private draft")))
        self.wait(for: [commandDone], timeout: 2)
        XCTAssertEqual(toasts, 0)
        XCTAssertTrue(self.manager.commands.filter { $0.installationId == id }.isEmpty)
    }

    func testTwoPluginTransformsComposeByPriorityAndStopClearsCache() throws {
        let permission = DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "hide empty panes")
        let later = try self.package(permissions: [permission], body: "await api.transforms.register({id:'later',slot:'profile',priority:10},input=>{if(input.panes.some(p=>p.id==='media'))throw Error('wrong transform order');return {hide:['files']}});")
        let laterId = try self.install(later, permissions: [permission])
        try self.result { self.manager.setEnabled(id: laterId, enabled: true, completion: $0) }.get()
        let earlier = try self.package(permissions: [permission], body: "await api.transforms.register({id:'earlier',slot:'profile',priority:-10},()=>({hide:['media']}));")
        let earlierId = try self.install(earlier, permissions: [permission])
        try self.result { self.manager.setEnabled(id: earlierId, enabled: true, completion: $0) }.get()
        let input: DGPluginJSON = .object(["panes": .array([
            .object(["id": .string("media"), "empty": .bool(true)]),
            .object(["id": .string("files"), "empty": .bool(true)]),
            .object(["id": .string("voice"), "empty": .bool(false)])
        ])])
        let output: DGPluginJSON = .object(["panes": .array([.object(["id": .string("voice"), "empty": .bool(false)])])])
        let updated = self.expectation(description: "composed transform cached")
        var updates = 0
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: { updates += 1; if updates == 1 { updated.fulfill() } }), input)
        self.wait(for: [updated], timeout: 3)
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: { XCTFail("cache hit unexpectedly scheduled work") }), output)
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: {}), output)
        XCTAssertEqual(updates, 1)
        try self.result { self.manager.setEnabled(id: earlierId, enabled: false, completion: $0) }.get()
        try self.result { self.manager.setEnabled(id: laterId, enabled: false, completion: $0) }.get()
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: { XCTFail("stopped transforms changed native input") }), input)
    }

    func testSavingIdenticalSettingsDuringTransformKeepsRevision() throws {
        let grant = DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "profile")
        let plugin = try self.package(permissions: [grant], body: """
            await api.transforms.register({id:'s',slot:'profile'},async()=>{
                await api.settings.set({});
                return {hide:['stories']};
            });
            """)
        let id = try self.install(plugin, permissions: [grant])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let revision = self.manager.viewTransformState(slot: "profile").revision
        let input = DGPluginJSON.object(["panes": .array([.object(["id": .string("stories"), "empty": .bool(true)])])])
        let updated = self.expectation(description: "profile updated")
        _ = self.manager.transformedViewModel(slot: "profile", input: input) { updated.fulfill() }
        self.wait(for: [updated], timeout: 3)
        XCTAssertEqual(self.manager.viewTransformState(slot: "profile").revision, revision)
        XCTAssertNotEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: {}), input)
    }

    func testStaleCommandRegistrationIsRejectedAfterRestart() throws {
        let grant = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings")
        let plugin = try self.package(permissions: [grant], body: "await api.commands.register({id:'c',title:'settings',placement:'settings',run:()=>{}});")
        let id = try self.install(plugin, permissions: [grant])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let old = try XCTUnwrap(self.manager.commands.first { $0.installationId == id })
        try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let current = try XCTUnwrap(self.manager.commands.first { $0.installationId == id })
        XCTAssertNotEqual(old.registrationId, current.registrationId)
        XCTAssertThrowsError(try self.result { self.manager.runCommand(installationId: id, commandId: old.id, registrationId: old.registrationId, completion: $0) }.get())
        try self.result { self.manager.runCommand(installationId: id, commandId: current.id, registrationId: current.registrationId, completion: $0) }.get()
    }

    func testChatListIdentityNotifiesActiveAdapter() throws {
        let grant = DGPluginPermission(capability: "ui.transform", scope: "chatList", reason: "list")
        let plugin = try self.package(permissions: [grant], body: "await api.transforms.register({id:'c',slot:'chatList'},()=>({hidden:[],order:[]}));")
        let id = try self.install(plugin, permissions: [grant])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let input: DGPluginJSON = .object(["items": .array([])])
        let ready = self.expectation(description: "identity available")
        _ = self.manager.resolvedViewModel(slot: "chatList", input: input) { ready.fulfill() }
        self.wait(for: [ready], timeout: 3)
        XCTAssertEqual(self.manager.resolvedViewModel(slot: "chatList", input: input, update: {}), input)
    }

    func testTransformRegistrationCannotWidenExactScope() throws {
        let permission = DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "profile only")
        let package = try self.package(permissions: [permission], body: "let denied=false;try{await api.transforms.register({id:'wrong-slot',slot:'chatList'},()=>({hidden:[]}))}catch(e){denied=e.code==='scope_denied'}if(!denied)throw Error('transform scope widened');")
        let id = try self.install(package, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let input: DGPluginJSON = .object(["items": .array([])])
        XCTAssertEqual(self.manager.transformedViewModel(slot: "chatList", input: input, update: { XCTFail("ungranted slot produced a patch") }), input)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testRevocationRejectsLateTransformPatchAndCache() throws {
        let transform = DGPluginPermission(capability: "ui.transform", scope: "profile", reason: "profile transform")
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "delayed native response")
        let package = try self.package(permissions: [transform, ui], body: "await api.transforms.register({id:'delayed',slot:'profile'},async()=>{await api.ui.toast('wait');return {hide:['media']}});")
        let id = try self.install(package, permissions: [transform, ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let requested = self.expectation(description: "transform awaits native callback")
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        var validity: (() -> Bool)?
        self.manager.nativeRequest = { _, method, _, valid, completion in
            guard method == "ui.toast" else { XCTFail("unexpected transform adapter"); completion(.failure(DGPluginError(code: "feature_unavailable", message: "unavailable"))); return }
            reply = completion; validity = valid; requested.fulfill()
        }
        let input: DGPluginJSON = .object(["panes": .array([.object(["id": .string("media"), "empty": .bool(true)])])])
        let invalidated = self.expectation(description: "revoked transform consumer refreshed")
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: { invalidated.fulfill() }), input)
        self.wait(for: [requested], timeout: 2)
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        XCTAssertEqual(validity?(), false)
        reply?(.success(.null))
        self.wait(for: [invalidated], timeout: 2)
        try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
        XCTAssertEqual(self.manager.transformedViewModel(slot: "profile", input: input, update: { XCTFail("stale transform repopulated cache") }), input)
    }

    func testStartupReportsScriptFailureWithoutExposingRawErrors() throws {
        let package = try self.package(body: "throw Error('private details');")
        let id = try self.install(package)
        let result = self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }
        guard case let .failure(error) = result else { return XCTFail("expected startup failure") }
        XCTAssertEqual(error.code, "runtime_error")
        XCTAssertEqual(error.message, "plugin startup script error")
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.lastError, error.message)
        XCTAssertTrue(self.manager.diagnostics(id: id).last?.hasSuffix(error.message) == true)
        try self.result { self.manager.resetData(id: id, completion: $0) }.get()
        let reset = try XCTUnwrap(self.manager.installations.first { $0.id == id })
        XCTAssertNil(reset.lastError)
        XCTAssertEqual(reset.state, .installedDisabled)
        XCTAssertFalse(reset.enabled)
        XCTAssertTrue(self.manager.diagnostics(id: id).isEmpty)
    }

    func testFailedUpdatedActivationRestoresPreviousCodeAndDataDisabled() throws {
        let pluginId = "dev.example.rollback-" + UUID().uuidString.lowercased()
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "persistent state")
        let v1 = try self.package(id: pluginId, permissions: [storage], signed: true, body: "const value=await api.storage.get('version');if(value===null)await api.storage.set('version','v1');else if(value!=='v1')throw Error('previous data not restored');")
        let id = try self.install(v1, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let v2 = try self.package(id: pluginId, version: "2.0.0", permissions: [storage], signed: true, body: "await api.storage.set('version','v2');throw Error('new activation failed');")
        XCTAssertEqual(try self.result { self.manager.install(v2, completion: $0) }.get(), id)
        XCTAssertThrowsError(try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get())
        let restored = try XCTUnwrap(self.manager.installations.first(where: { $0.id == id }))
        XCTAssertEqual(restored.manifest.version, "1.0.0")
        XCTAssertEqual(restored.digest, v1.digest)
        XCTAssertFalse(restored.enabled)
        XCTAssertNil(self.manager.nativeScope(installationId: id))
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testFailedActivationPreservesOtherAccountEditsUntilManualRollback() throws {
        let pluginId = "dev.example.preserve-" + UUID().uuidString.lowercased()
        let field: DGPluginJSON = .object(["type": .string("boolean"), "title": .string("flag"), "default": .bool(false)])
        let schema: DGPluginJSON = .object(["type": .string("object"), "properties": .object(["flag": field])])
        let first = try self.package(id: pluginId, schema: schema, signed: true, body: "")
        let id = try self.install(first)
        let next = try self.package(id: pluginId, version: "2.0.0", schema: schema, signed: true, body: "throw Error('failed')")
        _ = try self.result { self.manager.install(next, completion: $0) }.get()
        let other = DGPluginManager.shared(accountKey: UUID().uuidString)
        try self.result { other.updateSetting(id: id, key: "flag", value: .bool(true), reviewedDigest: next.digest, completion: $0) }.get()
        XCTAssertThrowsError(try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get())
        XCTAssertEqual(other.installations.first { $0.id == id }?.settings["flag"], .bool(true))
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.digest, next.digest)
        XCTAssertTrue(self.manager.canRollback(id: id))
        try self.result { self.manager.rollback(id: id, completion: $0) }.get()
        XCTAssertEqual(other.installations.first { $0.id == id }?.digest, first.digest)
    }

    func testLaterActivationFailureKeepsUpdatedVersion() throws {
        let pluginId = "dev.example.confirmed-" + UUID().uuidString.lowercased()
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "persistent state")
        let v1 = try self.package(id: pluginId, permissions: [storage], signed: true, body: "")
        let id = try self.install(v1, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let v2 = try self.package(id: pluginId, version: "2.0.0", permissions: [storage], signed: true, body: "const runs=(await api.storage.get('runs'))||0;await api.storage.set('runs',runs+1);if(runs>=1)throw Error('later activation failed');")
        XCTAssertEqual(try self.result { self.manager.install(v2, completion: $0) }.get(), id)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        try self.result { self.manager.setEnabled(id: id, enabled: false, completion: $0) }.get()
        XCTAssertThrowsError(try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get())
        let kept = try XCTUnwrap(self.manager.installations.first(where: { $0.id == id }))
        XCTAssertEqual(kept.manifest.version, "2.0.0")
        XCTAssertEqual(kept.digest, v2.digest)
        XCTAssertFalse(kept.enabled)
        XCTAssertTrue(self.manager.canRollback(id: id))
    }

    func testRollbackCannotResurrectRevokedGrants() throws {
        let pluginId = "dev.example.revoke-" + UUID().uuidString.lowercased()
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "persistent state")
        let v1 = try self.package(id: pluginId, permissions: [storage], signed: true, body: "await api.storage.set('private','old');")
        let id = try self.install(v1, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let v2 = try self.package(id: pluginId, version: "2.0.0", permissions: [storage], signed: true, body: "")
        _ = try self.result { self.manager.install(v2, completion: $0) }.get()
        try self.result { self.manager.setGrants(id: id, permissions: [], completion: $0) }.get()
        try self.result { self.manager.rollback(id: id, completion: $0) }.get()
        let restored = try XCTUnwrap(self.manager.installations.first(where: { $0.id == id }))
        XCTAssertTrue(restored.grants.isEmpty)
        XCTAssertFalse(restored.enabled)
        XCTAssertThrowsError(try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get())
    }

    func testEqualSemverBuildMetadataCannotReplaceReviewedVersion() throws {
        let pluginId = "dev.example.metadata-" + UUID().uuidString.lowercased()
        let first = try self.package(id: pluginId, version: "1.0.0+first", body: "")
        let id = try self.install(first)
        let equal = try self.package(id: pluginId, version: "1.0.0+second", body: "throw Error('unreviewed');")
        XCTAssertThrowsError(try self.result { self.manager.install(equal, completion: $0) }.get())
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.digest, first.digest)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.manifest.version, "1.0.0+first")
    }

    func testPausedUpdatePreservesEnablementUntilNewConsentIsNeeded() throws {
        let name = "dev.example.paused-" + UUID().uuidString.lowercased()
        let id = try self.install(self.package(id: name, signed: true, body: ""))
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        self.manager.setGloballyEnabled(false)
        defer { self.manager.setGloballyEnabled(true) }
        let update = try self.package(id: name, version: "2.0.0", signed: true, body: "")
        _ = try self.result { self.manager.install(update, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.enabled, true)
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings")
        let changed = try self.package(id: name, version: "3.0.0", permissions: [ui], signed: true, body: "")
        _ = try self.result { self.manager.install(changed, completion: $0) }.get()
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.state, .permissionRequired)
    }

    func testUpdateKeepsOtherAccountsEnabledOnlyWithRequiredGrants() throws {
        let pluginId = "dev.example.accounts-" + UUID().uuidString.lowercased()
        let first = try self.package(id: pluginId, signed: true, body: "")
        let id = try self.install(first)
        let other = DGPluginManager.shared(accountKey: UUID().uuidString)
        try self.result { other.setEnabled(id: id, enabled: true, reviewedDigest: first.digest, completion: $0) }.get()
        other.setAccountActive(true)
        defer { self.manager.setAccountActive(true) }
        let second = try self.package(id: pluginId, version: "2.0.0", signed: true, body: "")
        _ = try self.result { self.manager.install(second, completion: $0) }.get()
        XCTAssertEqual(other.installations.first { $0.id == id }?.enabled, true)
        let updated = try XCTUnwrap(other.installations.first { $0.id == id })
        XCTAssertTrue(updated.state == .starting || updated.state == .running)
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "render")
        let third = try self.package(id: pluginId, version: "3.0.0", permissions: [ui], signed: true, body: "")
        _ = try self.result { self.manager.install(third, completion: $0) }.get()
        let item = try XCTUnwrap(other.installations.first { $0.id == id })
        XCTAssertFalse(item.enabled)
        XCTAssertTrue(item.grants.isEmpty)
        XCTAssertEqual(item.state, .permissionRequired)
    }

    func testUpdateMigratesCompatibleSettingsAcrossAccounts() throws {
        let pluginId = "dev.example.migration-" + UUID().uuidString.lowercased()
        let flag: DGPluginJSON = .object(["type": .string("boolean"), "title": .string("flag"), "default": .bool(true)])
        let oldSchema: DGPluginJSON = .object(["type": .string("object"), "properties": .object(["keep": flag, "removed": flag, "changed": flag])])
        let text: DGPluginJSON = .object(["type": .string("string"), "title": .string("title"), "default": .string("new")])
        let newSchema: DGPluginJSON = .object(["type": .string("object"), "properties": .object(["keep": flag, "added": flag, "changed": text])])
        let first = try self.package(id: pluginId, schema: oldSchema, signed: true, body: "")
        let id = try self.install(first)
        let other = DGPluginManager.shared(accountKey: "migration-" + UUID().uuidString)
        try self.result { self.manager.updateSettings(id: id, values: ["keep": .bool(false), "removed": .bool(true), "changed": .bool(false)], completion: $0) }.get()
        try self.result { other.updateSettings(id: id, values: ["keep": .bool(false)], completion: $0) }.get()
        let update = try self.package(id: pluginId, version: "2.0.0", schema: newSchema, signed: true, body: "")
        _ = try self.result { self.manager.install(update, completion: $0) }.get()
        let expected: [String: DGPluginJSON] = ["keep": .bool(false), "added": .bool(true), "changed": .string("new")]
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.settings, expected)
        XCTAssertEqual(other.installations.first { $0.id == id }?.settings, expected)
        try self.result { self.manager.resetData(id: id, completion: $0) }.get()
        XCTAssertTrue(other.canRollback(id: id))
        try self.result { other.rollback(id: id, completion: $0) }.get()
        XCTAssertEqual(other.installations.first { $0.id == id }?.settings["keep"], .bool(false))
        XCTAssertEqual(self.manager.installations.first { $0.id == id }?.settings["keep"], .bool(true))
    }

    func testResetDataCannotResurrectPrivateStateThroughRollback() throws {
        let pluginId = "dev.example.reset-" + UUID().uuidString.lowercased()
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "persistent state")
        let first = try self.package(id: pluginId, permissions: [storage], signed: true, body: "await api.storage.set('private','secret');")
        let id = try self.install(first, permissions: [storage])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        let update = try self.package(id: pluginId, version: "2.0.0", permissions: [storage], signed: true, body: "if(await api.storage.get('private')!==null)throw Error('deleted private state resurrected');")
        _ = try self.result { self.manager.install(update, completion: $0) }.get()
        try self.result { self.manager.resetData(id: id, completion: $0) }.get()
        XCTAssertFalse(self.manager.canRollback(id: id))
        XCTAssertThrowsError(try self.result { self.manager.rollback(id: id, completion: $0) }.get())
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
    }

    func testDetachedActivationRepliesCannotBorrowLaterGesture() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "activation notice")
        let composer = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "gesture-bound draft")
        let package = try self.package(permissions: [ui, composer], body: "api.ui.toast('hold').then(async()=>{let denied=false;try{await api.composer.getActiveDraft()}catch(e){denied=e.code==='permission_denied'}if(!denied)throw Error('detached activation borrowed a gesture')});")
        let id = try self.install(package, permissions: [ui, composer])
        let requested = self.expectation(description: "detached activation native wait")
        let activated = self.expectation(description: "activation drains detached native replies")
        var delayed: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        var composerCalls = 0
        self.manager.nativeRequest = { _, method, _, _, completion in
            if method == "ui.toast" { delayed = completion; requested.fulfill() }
            else { composerCalls += 1; completion(.success(.null)) }
        }
        self.manager.setEnabled(id: id, enabled: true) { result in
            if case let .failure(error) = result { XCTFail("activation failed: " + error.code) }
            activated.fulfill()
        }
        self.wait(for: [requested], timeout: 2)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .starting)
        delayed?(.success(.null))
        self.wait(for: [activated], timeout: 3)
        XCTAssertEqual(composerCalls, 0)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testEnvironmentTracksThemeGrantAndRevocation() throws {
        let theme = DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "read appearance")
        self.manager.updateEnvironment(locale: "ru", appearance: "dark")
        let package = try self.package(optionalPermissions: [theme], body: """
            const env = await api.environment.get();
            const granted = await api.capabilities.has('theme.read');
            if (env.locale !== 'ru' || (granted ? env.appearance !== 'dark' : 'appearance' in env)) throw Error('incorrect environment');
            """)
        let id = try self.install(package)
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        for granted in [true, false] {
            try self.result { self.manager.setGrant(id: id, permission: theme, granted: granted, reviewedDigest: package.digest, completion: $0) }.get()
            XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
        }
    }

    func testObservedMessageUsesEncodedEventLimit() throws {
        let read = DGPluginPermission(capability: "messages.read", scope: "selectedChats", reason: "read selection")
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "report delivery")
        let package = try self.package(permissions: [read, ui], body: """
            await api.events.on('message.observed', async ({data}) => {
                if (data.handle === 'full' && data.text === '文'.repeat(16384) && !data.textTruncated) await api.ui.toast('full');
                if (data.handle === 'short' && data.textTruncated === true && data.text.length > 0 && data.text.length < 16384) await api.ui.toast('short');
            });
            """)
        let id = try self.install(package, permissions: [read, ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        for (handle, character) in [("full", "文"), ("short", "\u{0001}")] {
            let delivered = self.expectation(description: handle)
            self.manager.nativeRequest = { _, method, params, _, completion in
                if method == "ui.toast", params.objectValue?["text"] == .string(handle) { delivered.fulfill() }
                completion(.success(.null))
            }
            self.manager.emitNativeEvent(name: "message.observed", payload: .object(["handle": .string(handle), "text": .string(String(repeating: character, count: 16384))]), installationId: id)
            self.wait(for: [delivered], timeout: 3)
        }
    }

    func testEventsRequireTheirOwnExactGrantAndNeverCreateGesture() throws {
        let storage = DGPluginPermission(capability: "storage.local", scope: "pluginAccount", reason: "event counters")
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "event check command")
        let theme = DGPluginPermission(capability: "theme.read", scope: "currentTheme", reason: "theme event")
        let composer = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "gesture-bound draft")
        let delivered = self.expectation(description: "granted event delivered")
        let gestureDenied = self.expectation(description: "event cannot create native gesture")
        var composerCalls = 0
        self.manager.nativeRequest = { _, method, params, _, completion in
            if method == "composer.getActiveDraft" { composerCalls += 1 }
            if params.objectValue?["text"] == .string("theme delivered") { delivered.fulfill() }
            if params.objectValue?["text"] == .string("gesture denied") { gestureDenied.fulfill() }
            completion(.success(.null))
        }
        let granted = try self.package(permissions: [storage, ui, theme, composer], body: "await api.events.on('theme.changed',async event=>{if(event.version!==1||typeof event.id!=='string'||event.data.appearance!=='dark')throw Error('invalid event envelope');await api.storage.set('theme',true);await api.ui.toast('theme delivered')});await api.events.on('locale.changed',async()=>{let denied=false;try{await api.composer.getActiveDraft()}catch(e){denied=e.code==='permission_denied'}if(!denied)throw Error('event acquired gesture');await api.ui.toast('gesture denied')});")
        let grantedId = try self.install(granted, permissions: [storage, ui, theme, composer])
        try self.result { self.manager.setEnabled(id: grantedId, enabled: true, completion: $0) }.get()
        let denied = try self.package(permissions: [storage, ui], body: "await api.events.on('theme.changed',async()=>{await api.storage.set('leak',true)});await api.commands.register({id:'assert',title:'assert',placement:'settings',async run(){if(await api.storage.get('leak')!==null)throw Error('theme event delivered without grant')}});")
        let deniedId = try self.install(denied, permissions: [storage, ui])
        try self.result { self.manager.setEnabled(id: deniedId, enabled: true, completion: $0) }.get()
        self.manager.emitNativeEvent(name: "theme.changed", payload: .object(["appearance": .string("dark")]))
        self.wait(for: [delivered], timeout: 3)
        self.manager.emitNativeEvent(name: "locale.changed", payload: .object(["locale": .string("ru")]), installationId: grantedId)
        self.wait(for: [gestureDenied], timeout: 3)
        try self.result { self.manager.runCommand(installationId: deniedId, commandId: "assert", completion: $0) }.get()
        XCTAssertEqual(composerCalls, 0)
    }

    func testSuccessfulSiblingDoesNotResetOutgoingHandlerFailures() throws {
        let permission = DGPluginPermission(capability: "messages.intercept", scope: "activeComposer", reason: "intercept drafts")
        let plugin = try self.package(permissions: [permission], body: """
            await api.messages.beforeSend({id:'first',priority:0},()=>({}));
            await api.messages.beforeSend({id:'second',priority:1},()=>{throw Error('failed')});
            """)
        let id = try self.install(plugin, permissions: [permission])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        for code in ["plugin_error", "plugin_error", "runtime_error"] {
            let result = self.result { self.manager.interceptOutgoingText("draft", completion: $0) }
            guard case let .failure(error) = result else { return XCTFail("failed handler allowed a send") }
            XCTAssertEqual(error.code, code)
        }
        XCTAssertFalse(self.manager.interceptsOutgoingMessages)
        XCTAssertEqual(try self.result { self.manager.interceptOutgoingText("draft", completion: $0) }.get(), "draft")
    }

    func testMessageAndNoticeLimitsSurviveRestart() throws {
        let permissions = [
            DGPluginPermission(capability: "messages.edit", scope: "selectedMessages", reason: "edit selected messages"),
            DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "display notices")
        ]
        let plugin = try self.package(permissions: permissions, body: """
            for (let i=0;i<5;i++) {
              try { await api.messages.edit({handle:'selected',text:'edited'}) } catch(e) { if(e.code!=='rate_limited') throw e }
              try { await api.ui.toast('notice') } catch(e) { if(e.code!=='rate_limited') throw e }
            }
            """)
        let id = try self.install(plugin, permissions: permissions)
        var calls: [String] = []
        self.manager.nativeRequest = { _, method, _, _, completion in
            calls.append(method)
            completion(.success(.null))
        }
        for enabled in [true, false, true] {
            try self.result { self.manager.setEnabled(id: id, enabled: enabled, completion: $0) }.get()
        }
        XCTAssertEqual(calls.filter { $0 == "messages.edit" }.count, 5)
        XCTAssertEqual(calls.filter { $0 == "ui.toast" }.count, 5)
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.state, .running)
    }

    func testFatalEditDuringSettingsClosePreservesPausedPlugin() throws {
        let ui = DGPluginPermission(capability: "ui.contribute", scope: "settings", reason: "settings page")
        let plugin = try self.package(permissions: [ui], body: """
            const edit=api.ui.callback(async()=>{await api.ui.toast('editing');return new Promise(()=>{})});
            await api.commands.register({id:'show',title:'show',placement:'settings',run:()=>api.ui.render({id:'page',title:'page',nodes:[{id:'field',type:'input',title:'field',callbackId:edit.id}]})});
            """)
        let id = try self.install(plugin, permissions: [ui])
        try self.result { self.manager.setEnabled(id: id, enabled: true, completion: $0) }.get()
        self.manager.setGloballyEnabled(false)
        defer { self.manager.nativeRender = nil; self.manager.setGloballyEnabled(true) }
        let owner = UUID()
        try self.result { self.manager.prepareSettings(id: id, owner: owner, completion: $0) }.get()
        var invoke: ((String, DGPluginJSON) -> Void)?
        var reply: ((Result<DGPluginJSON, DGPluginError>) -> Void)?
        let entered = self.expectation(description: "edit pending")
        let closed = self.expectation(description: "settings runtime stopped")
        self.manager.nativeRender = { _, _, _, _, _, callback, _ in
            invoke = callback
            return .success { closed.fulfill() }
        }
        self.manager.nativeRequest = { _, _, _, _, completion in
            reply = completion
            entered.fulfill()
        }
        try self.result { self.manager.runCommand(installationId: id, commandId: "show", completion: $0) }.get()
        try XCTUnwrap(invoke)("field", .string("draft"))
        self.wait(for: [entered], timeout: 5)
        self.manager.closeSettings(id: id, owner: owner)
        try XCTUnwrap(reply)(.success(.null))
        self.wait(for: [closed], timeout: 5)
        XCTAssertNil(self.manager.nativeScope(installationId: id))
        XCTAssertEqual(self.manager.installations.first(where: { $0.id == id })?.enabled, true)
        XCTAssertTrue(self.manager.diagnostics(id: id).isEmpty)
    }
}
