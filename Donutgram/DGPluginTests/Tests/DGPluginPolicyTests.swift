import Foundation
import XCTest
import DGPluginModel
import DGPluginHost

final class DGPluginPolicyTests: XCTestCase {
    private func manifest(profile: String = "localPrivate", permissions: [DGPluginPermission] = [], settings: DGPluginJSON? = nil) -> DGPluginManifest {
        return DGPluginManifest(id: "dev.example.policy", name: "policy", version: "1.0.0", description: "policy test", permissions: permissions, settingsSchema: settings, profile: profile)
    }

    func testSettingsMustFitInsideTheReadReply() throws {
        let field: DGPluginJSON = .object(["type": .string("string"), "title": .string("text")])
        var fields: [String: DGPluginJSON] = [:]
        var values: [String: DGPluginJSON] = [:]
        for key in "abcdefghijklmnop" {
            fields[String(key)] = field
            values[String(key)] = .string(String(repeating: "a", count: 4096))
        }
        let plugin = manifest(settings: .object(["type": .string("object"), "properties": .object(fields)]))
        values["p"] = .string(String(repeating: "a", count: 3972))
        XCTAssertNoThrow(try DGPluginPolicy.validateSettings(values, manifest: plugin))
        values["p"] = .string(String(repeating: "a", count: 3973))
        XCTAssertThrowsError(try DGPluginPolicy.validateSettings(values, manifest: plugin))
    }

    func testSelectedFileMustFitAfterEscaping() throws {
        let plain = String(repeating: "a", count: 49152)
        XCTAssertEqual(try DGPluginPolicy.selectedFileReply(plain).objectValue?["text"], .string(plain))
        XCTAssertThrowsError(try DGPluginPolicy.selectedFileReply(String(repeating: "\n", count: 40000)))
    }

    func testForbiddenEffectsHaveNoMethodRule() {
        for method in ["account.logout", "account.delete", "sessions.terminate", "auth.getKey", "keychain.read", "payments.transfer", "stars.spend", "gifts.transfer", "rawRequest", "runNative", "objc.invoke", "postbox.get", "permissions.grant", "plugins.install"] {
            XCTAssertNil(DGPluginPolicy.methods[method], method)
        }
    }

    func testMessageAutomationNeedsDistinctPrivatePermissions() throws {
        for (method, capability, scope) in [("messages.send", "messages.send", "chosenRecipient"), ("messages.edit", "messages.edit", "selectedMessages"), ("messages.delete", "messages.delete", "selectedMessages"), ("messages.interceptor.register", "messages.intercept", "activeComposer")] {
            XCTAssertEqual(DGPluginPolicy.methods[method]?.capability, capability)
            XCTAssertEqual(DGPluginPolicy.methods[method]?.scope, scope)
            XCTAssertEqual(DGPluginPolicy.methods[method]?.requiresGesture, method == "messages.send")
            let permission = DGPluginPermission(capability: capability, scope: scope, reason: "message automation")
            XCTAssertThrowsError(try DGPluginPolicy.validateProfile(self.manifest(profile: "publicNetwork", permissions: [permission])))
            XCTAssertNoThrow(try DGPluginPolicy.validateProfile(self.manifest(permissions: [permission])))
        }
        let input = try DGPluginOutgoingMessage.input(".testdonut")
        XCTAssertEqual(try DGPluginOutgoingMessage.apply(input: input, patch: .object(["text": .string("replacement")])), .object(["text": .string("replacement"), "cancelled": .bool(false)]))
        XCTAssertEqual(try DGPluginOutgoingMessage.apply(input: input, patch: .object(["cancel": .bool(true)])), .object(["text": .string(".testdonut"), "cancelled": .bool(true)]))
        for patch: DGPluginJSON in [.object(["text": .number(1)]), .object(["text": .string("")]), .object(["cancel": .string("yes")]), .object(["recipient": .string("forged")]), .object(["text": .string(String(repeating: "a", count: 4097))])] {
            XCTAssertThrowsError(try DGPluginOutgoingMessage.apply(input: input, patch: patch))
        }
    }

    func testBridgeJsonNestingIsBoundedBeforeCustomDecodingRecurses() {
        let input = String(repeating: "[", count: 80) + "null" + String(repeating: "]", count: 80)
        XCTAssertThrowsError(try JSONDecoder().decode(DGPluginJSON.self, from: Data(input.utf8)))
        XCTAssertEqual(try JSONDecoder().decode(DGPluginJSON.self, from: Data("{\"a\":[1,true,null]}".utf8)), .object(["a": .array([.number(1), .bool(true), .null])]))
        var nested = DGPluginJSON.null
        for _ in 0 ..< 30 { nested = .array([nested]) }
        XCTAssertThrowsError(try nested.validateLimits())
        XCTAssertThrowsError(try DGPluginJSON.array(Array(repeating: .null, count: 8192)).validateLimits())
        XCTAssertThrowsError(try DGPluginJSON.number(.infinity).validateLimits())
    }

    func testUnavailableAdaptersFailClosed() {
        XCTAssertNil(DGPluginPolicy.methods["ui.transform"])
        for method in ["composer.getActiveDraft", "composer.replaceSelection", "selection.get", "messages.read", "peers.read", "chats.metadata", "messages.prepare", "messages.sendInteractive", "navigation.open", "files.pick", "notifications.local", "translation.request"] {
            XCTAssertEqual(DGPluginPolicy.methods[method]?.requiresGesture, true, method)
        }
        XCTAssertEqual(DGPluginPolicy.methods["files.read"]?.requiresGesture, false)
        XCTAssertEqual(DGPluginPolicy.methods["files.read"]?.capability, "files.userSelected")
        XCTAssertEqual(DGPluginPolicy.methods["files.read"]?.scope, "selectedFile")
    }

    func testProfileSeparationIncludesOptionalPermissions() {
        let network = DGPluginPermission(capability: "network.public", scope: "declaredOrigins", reason: "test", origins: ["https://example.org"])
        let privateData = DGPluginPermission(capability: "composer.read", scope: "activeComposer", reason: "test")
        XCTAssertThrowsError(try DGPluginPolicy.validateProfile(self.manifest(permissions: [network])))
        XCTAssertThrowsError(try DGPluginPolicy.validateProfile(self.manifest(profile: "publicNetwork", permissions: [privateData])))
        let optional = DGPluginManifest(id: "dev.example.policy", name: "policy", version: "1.0.0", description: "test", optionalPermissions: [network])
        XCTAssertThrowsError(try DGPluginPolicy.validateProfile(optional))
        XCTAssertNoThrow(try DGPluginPolicy.validateProfile(self.manifest(profile: "publicNetwork", permissions: [network])))
        XCTAssertThrowsError(try DGPluginPolicy.validateProfile(self.manifest(profile: "allowEverything")))
    }

    func testPermissionKeysDoNotWidenScopeOrOrigins() {
        let first = DGPluginPermission(capability: "network.public", scope: "declaredOrigins", reason: "one", origins: ["https://a.example", "https://b.example"])
        let reordered = DGPluginPermission(capability: "network.public", scope: "declaredOrigins", reason: "two", origins: Array(first.origins.reversed()))
        let widened = DGPluginPermission(capability: "network.public", scope: "declaredOrigins", reason: "one", origins: first.origins + ["https://c.example"])
        let otherScope = DGPluginPermission(capability: "network.public", scope: "all", reason: "one", origins: first.origins)
        XCTAssertEqual(DGPluginPolicy.permissionKey(first), DGPluginPolicy.permissionKey(reordered))
        XCTAssertNotEqual(DGPluginPolicy.permissionKey(first), DGPluginPolicy.permissionKey(widened))
        XCTAssertNotEqual(DGPluginPolicy.permissionKey(first), DGPluginPolicy.permissionKey(otherScope))
    }

    func testSettingsValidateTypeBoundsEnumAndUnknownKeys() throws {
        let schema: DGPluginJSON = .object(["type": .string("object"), "properties": .object([
            "count": .object(["type": .string("integer"), "title": .string("count"), "minimum": .number(1), "maximum": .number(5), "default": .number(2)]),
            "label": .object(["type": .string("string"), "title": .string("label"), "maxLength": .number(4), "enum": .array([.string("safe"), .string("ok")]), "default": .string("safe")]),
            "enabled": .object(["type": .string("boolean"), "title": .string("enabled"), "default": .bool(true)])
        ])])
        let manifest = self.manifest(settings: schema)
        XCTAssertNoThrow(try DGPluginPolicy.validateSettings(["count": .number(3), "label": .string("ok"), "enabled": .bool(false)], manifest: manifest))
        let invalidValues: [[String: DGPluginJSON]] = [
            ["count": .number(0)], ["count": .number(6)], ["count": .number(1.5)], ["count": .number(.infinity)],
            ["enabled": .number(1)], ["label": .string("longer")], ["label": .string("no")], ["unknown": .bool(true)]
        ]
        for values in invalidValues {
            XCTAssertThrowsError(try DGPluginPolicy.validateSettings(values, manifest: manifest))
        }
        XCTAssertEqual(DGPluginPolicy.settingsDefaults(manifest), ["count": .number(2), "label": .string("safe"), "enabled": .bool(true)])
        XCTAssertThrowsError(try DGPluginPolicy.validateSettings(["unknown": .bool(true)], manifest: self.manifest()))
    }

    func testLocalTransformsCannotHideNonemptyOrPinnedContent() throws {
        let profile: DGPluginJSON = .object(["panes": .array([
            .object(["id": .string("media"), "empty": .bool(true)]),
            .object(["id": .string("files"), "empty": .bool(false)])
        ])])
        let expected: DGPluginJSON = .object(["panes": .array([.object(["id": .string("files"), "empty": .bool(false)])])])
        XCTAssertEqual(try DGPluginViewTransform.apply(slot: "profile", input: profile, patch: .object(["hide": .array([.string("media")])])), expected)
        for ids in [["files"], ["unknown"], ["media", "media"]] {
            XCTAssertThrowsError(try DGPluginViewTransform.apply(slot: "profile", input: profile, patch: .object(["hide": .array(ids.map(DGPluginJSON.string))])))
        }
        let items: [DGPluginJSON] = [
            .object(["handle": .string("p1"), "title": .string("first pinned"), "unread": .number(0), "pinned": .bool(true)]),
            .object(["handle": .string("p2"), "title": .string("second pinned"), "unread": .number(1), "pinned": .bool(true)]),
            .object(["handle": .string("u1"), "title": .string("one"), "unread": .number(2), "pinned": .bool(false)]),
            .object(["handle": .string("u2"), "title": .string("two"), "unread": .number(3), "pinned": .bool(false)])
        ]
        let chats: DGPluginJSON = .object(["items": .array(items)])
        XCTAssertEqual(try DGPluginViewTransform.apply(slot: "chatList", input: chats, patch: .object(["order": .array([.string("u2")])])), .object(["items": .array([items[0], items[1], items[3], items[2]])]))
        let overlap: DGPluginJSON = .object(["order": .array([.string("u2"), .string("u1")]), "hidden": .array([.string("u2")])])
        XCTAssertEqual(try DGPluginViewTransform.apply(slot: "chatList", input: chats, patch: overlap), .object(["items": .array(Array(items.prefix(3)))]))
        let invalidPatches: [DGPluginJSON] = [.object(["hidden": .array([.string("p1")])]), .object(["order": .array([.string("p2")])]), .object(["order": .array([.string("unknown")])]), .object(["hidden": .array([.string("u1"), .string("u1")])])]
        for patch in invalidPatches {
            XCTAssertThrowsError(try DGPluginViewTransform.apply(slot: "chatList", input: chats, patch: patch))
        }
    }

    func testDisplayLinkTransformsKeepDestinationsAndRejectControls() throws {
        let input: DGPluginJSON = .object(["items": .array([.object(["handle": .string("link1"), "title": .string("original"), "url": .string("https://example.org/unchanged")])])])
        let patch: DGPluginJSON = .object(["labels": .array([.object(["handle": .string("link1"), "text": .string("clean label")])])])
        let result = try DGPluginViewTransform.apply(slot: "displayLinks", input: input, patch: patch)
        XCTAssertEqual(result, .object(["items": .array([.object(["handle": .string("link1"), "title": .string("clean label"), "url": .string("https://example.org/unchanged")])])]))
        let destinationPatch: DGPluginJSON = .object(["labels": .array([.object(["handle": .string("link1"), "text": .string("label"), "url": .string("https://attacker.example")])])])
        XCTAssertThrowsError(try DGPluginViewTransform.apply(slot: "displayLinks", input: input, patch: destinationPatch))
        for text in ["line\nbreak", "bad\u{007f}", "bad\u{0085}", "bad\u{202e}", "bad\u{2066}"] {
            let controlPatch: DGPluginJSON = .object(["labels": .array([.object(["handle": .string("link1"), "text": .string(text)])])])
            XCTAssertThrowsError(try DGPluginViewTransform.apply(slot: "displayLinks", input: input, patch: controlPatch))
        }
    }
}
