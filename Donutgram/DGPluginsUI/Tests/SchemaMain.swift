import Foundation
import DGPluginModel

@main
struct DGPluginPageSchemaTests {
    static var passed = 0

    static func page(_ nodes: [DGPluginJSON], extra: [String: DGPluginJSON] = [:]) -> DGPluginJSON {
        var value: [String: DGPluginJSON] = ["id": .string("test.page"), "title": .string("test page"), "nodes": .array(nodes)]
        for (key, item) in extra { value[key] = item }
        return .object(value)
    }

    static func node(_ type: String, id: String = "node", fields: [String: DGPluginJSON] = [:]) -> DGPluginJSON {
        var value: [String: DGPluginJSON] = ["id": .string(id), "type": .string(type)]
        for (key, item) in fields { value[key] = item }
        return .object(value)
    }

    static func state(_ value: DGPluginJSON) throws -> DGPluginRenderedState {
        return try DGPluginRenderedState(page: value, pluginName: "verified host name", validity: { true }, callback: { _, _ in })
    }

    static func accepts(_ name: String, _ value: DGPluginJSON) throws {
        let _ = try state(value)
        passed += 1
        print("passed: " + name)
    }

    static func rejects(_ name: String, _ value: DGPluginJSON) throws {
        do { let _ = try state(value) }
        catch { passed += 1; print("passed: " + name); return }
        throw DGPluginError(code: "test_failure", message: "accepted hostile page: " + name)
    }

    static func main() throws {
        guard dgPluginSettingDisplayedDraft("0.", savedValue: .number(0), currentValue: .number(0)) == "0.",
              dgPluginSettingDisplayedDraft("0.", savedValue: .number(0), currentValue: .number(2)) == nil,
              dgPluginSettingDisplayedDraft("0.05", savedValue: nil, currentValue: .number(0)) == "0.05",
              dgPluginSettingDisplayedDraft("-", savedValue: nil, currentValue: .number(2)) == "-",
              dgPluginSettingDisplayedDraft("0.05", savedValue: .number(0.05), currentValue: .number(0.1)) == nil else {
            throw DGPluginError(code: "test_failure", message: "numeric draft hides an external update or interrupts typing")
        }

        for russian in [true, false] {
            let argument = dgPluginErrorDescription(DGPluginError(code: "invalid_argument", message: "the plugin interface reported an error"), russian: russian)
            let empty = dgPluginErrorDescription(DGPluginError(code: "empty_package", message: "plugin package is empty"), russian: russian)
            let oversized = dgPluginErrorDescription(DGPluginError(code: "package_limit", message: "plugin package exceeds limits"), russian: russian)
            precondition(argument.contains(russian ? "значение" : "value"))
            precondition(empty.contains(russian ? "пуст" : "empty") && !empty.contains("8"))
            precondition(oversized.contains("8"))
            passed += 1
        }

        var typed: String? = "ab"
        var persisted: DGPluginJSON = .string("a")
        let applyText = { dgPluginSettingLiveText(draft: typed, savedValue: nil, currentValue: persisted) }
        typed = "abc"
        precondition(applyText() == "abc")
        typed = ""
        precondition(applyText() == "")
        persisted = .string("abcd")
        typed = nil
        precondition(applyText() == "abcd")
        precondition(dgPluginSettingLiveText(draft: "1.", savedValue: .number(1), currentValue: .number(1)) == "1.")
        precondition(dgPluginSettingLiveText(draft: "1.", savedValue: .number(1), currentValue: .number(2)) == "2")
        passed += 1

        for type in ["input", "multiline"] {
            func render(_ value: String, callback: String = "change") throws -> DGPluginRenderedState {
                return try state(page([node(type, fields: ["value": .string(value), "callbackId": .string(callback)])]))
            }
            let fields = ["first", "second"].map { node(type, id: $0, fields: ["value": .string(""), "callbackId": .string($0)]) }
            let before = try state(page(fields))
            let first = before.inputToken(for: "first")
            let second = before.inputToken(for: "second")
            let after = try state(page([fields[1], fields[0]]))
            after.inheritInputs(from: before, acknowledgedThrough: 0)
            guard first != second, after.inputToken(for: "first") == first, after.inputToken(for: "second") == second else {
                throw DGPluginError(code: "test_failure", message: "reordering inputs changed their identity")
            }
            let original = try render("")
            let token = original.inputToken(for: "node")
            original.invoke(original.nodes[0], value: .string("a"))
            original.invoke(original.nodes[0], value: .string("ab"))
            let delayed = try render("a")
            delayed.inheritInputs(from: original, acknowledgedThrough: 0)
            let current = try render("AB")
            current.inheritInputs(from: delayed, acknowledgedThrough: ProcessInfo.processInfo.systemUptime)
            let replaced = try render("", callback: "other")
            replaced.inheritInputs(from: delayed, acknowledgedThrough: 0)
            guard delayed.values["node"] == .string("ab"), delayed.inputTokens["node"] == token,
                  current.values["node"] == nil, current.inputTokens["node"] == token,
                  replaced.values["node"] == nil, replaced.inputToken(for: "node") != token else {
                throw DGPluginError(code: "test_failure", message: "stale render overwrote input or transferred it to another field")
            }
        }

        for kind in ["toggle", "select", "slider", "stepper"] {
            func control(_ restricted: Bool = false, callback: String = "change") throws -> DGPluginRenderedState {
                var fields: [String: DGPluginJSON] = ["callbackId": .string(callback), "value": .bool(true)]
                if kind == "select" {
                    fields["options"] = .array((restricted ? [true] : [true, false]).map {
                        .object(["title": .string(String($0)), "value": .bool($0)])
                    })
                } else if kind != "toggle" {
                    fields["value"] = .number(0)
                    fields["minimum"] = .number(0)
                    fields["maximum"] = .number(4)
                    fields["step"] = .number(restricted ? 2 : 1)
                }
                return try state(page([node(kind, fields: fields)]))
            }
            let original = try control()
            if kind == "slider" || kind == "stepper" {
                let token = original.inputToken(for: "node")
                func update(_ target: DGPluginRenderedState, _ value: Double) {
                    if let input = target.numericInput(id: "node", token: token, minimum: 0, maximum: 4, step: 1) {
                        target.invoke(input, value: .number(value))
                    }
                }
                update(original, 1)
                update(original, 2)
                precondition(original.values["node"] == .number(2))
                let next = try control()
                next.inheritInputs(from: original, acknowledgedThrough: 0)
                update(next, 3)
                precondition(next.values["node"] == .number(3))
                for other in [try control(true), try control(callback: "new")] {
                    other.inheritInputs(from: next, acknowledgedThrough: ProcessInfo.processInfo.systemUptime)
                    update(other, 4)
                    precondition(other.values["node"] == nil)
                }
                passed += 1
            }
            let edit: DGPluginJSON = kind == "slider" || kind == "stepper" ? .number(3) : .bool(false)
            original.invoke(original.nodes[0], value: edit)
            let delayed = try control()
            delayed.inheritInputs(from: original, acknowledgedThrough: 0)
            let acknowledged = try control()
            acknowledged.inheritInputs(from: delayed, acknowledgedThrough: ProcessInfo.processInfo.systemUptime)
            let replaced = try control(callback: "other")
            replaced.inheritInputs(from: delayed, acknowledgedThrough: 0)
            let restricted = try control(true)
            restricted.inheritInputs(from: delayed, acknowledgedThrough: 0)
            guard delayed.values["node"] == edit, acknowledged.values["node"] == nil,
                  replaced.values["node"] == nil, kind == "toggle" || restricted.values["node"] == nil else {
                throw DGPluginError(code: "test_failure", message: "invalid pending edit transfer for " + kind)
            }
        }

        let astral = String(repeating: "\u{1f600}", count: 4096)
        guard dgPluginTextWithinLimit(astral, limit: 4096, unicodeScalars: true),
              !dgPluginTextWithinLimit(astral, limit: 4096, unicodeScalars: false),
              !dgPluginTextWithinLimit(astral + "x", limit: 4096, unicodeScalars: true),
              !dgPluginTextWithinLimit("e\u{301}", limit: 1, unicodeScalars: true) else {
            throw DGPluginError(code: "test_failure", message: "setting text limit does not count unicode scalars")
        }

        let number: DGPluginJSON = .object(["type": .string("number")])
        let integer: DGPluginJSON = .object(["type": .string("integer")])
        let boundedInteger: [String: DGPluginJSON] = ["type": .string("integer"), "minimum": .number(5), "maximum": .number(10)]
        guard dgPluginIntegerStepper(boundedInteger, current: nil) == nil,
              dgPluginIntegerStepper(boundedInteger, current: 5)?.value == 5,
              dgPluginIntegerStepper(["type": .string("integer")], current: 0) == nil,
              dgPluginIntegerStepper(["type": .string("integer"), "minimum": .number(0), "maximum": .number(2000000)], current: 0) == nil,
              dgPluginIntegerStepper(["type": .string("integer"), "minimum": .number(1234567), "maximum": .number(1234569)], current: 1234568)?.value == 1234568,
              try dgPluginSettingDraftValue("1000001", schema: integer) == .number(1000001),
              dgPluginNumericText(1234567) == "1234567", dgPluginNumericText(1234568) == "1234568" else {
            throw DGPluginError(code: "test_failure", message: "integer controls restrict valid values or lose precision")
        }
        guard try dgPluginSettingDraftValue("0.05", schema: number) == .number(0.05),
              try dgPluginSettingDraftValue("0.", schema: number) == .number(0),
              try dgPluginSettingDraftValue("-2", schema: integer) == .number(-2),
              try dgPluginSettingDraftValue("text", schema: nil) == .string("text") else {
            throw DGPluginError(code: "test_failure", message: "draft flush used the wrong setting type")
        }
        let boundedNumber: DGPluginJSON = .object(["type": .string("number"), "minimum": .number(-1), "maximum": .number(2)])
        guard try dgPluginSettingDraftValue("-1", schema: boundedNumber) == .number(-1),
              try dgPluginSettingDraftValue("2", schema: boundedNumber) == .number(2),
              (try? dgPluginSettingDraftValue("-1.1", schema: boundedNumber)) == nil,
              (try? dgPluginSettingDraftValue("2.1", schema: boundedNumber)) == nil else {
            throw DGPluginError(code: "test_failure", message: "numeric draft range is incorrect")
        }
        passed += 1
        for text in ["-", "", "0..5", "inf", "nan"] {
            do {
                _ = try dgPluginSettingDraftValue(text, schema: number)
                throw DGPluginError(code: "test_failure", message: "invalid numeric draft accepted")
            } catch let error as DGPluginError where error.code == "invalid_argument" {}
        }
        do {
            _ = try dgPluginSettingDraftValue("0.05", schema: integer)
            throw DGPluginError(code: "test_failure", message: "fractional integer draft accepted")
        } catch let error as DGPluginError where error.code == "invalid_argument" {}

        for (minimum, maximum, step) in [(0.0, 1.0, 0.3), (-2.0, 0.0, 0.3), (0.0, 1.0, 0.1)] {
            for index in 0...1000 {
                let raw = minimum + Double(index) / 1000 * (maximum - minimum)
                let value = dgPluginNumericControlValue(raw, minimum: minimum, maximum: maximum, step: step)
                let position = (value - minimum) / step
                guard value >= minimum, value <= maximum, abs(position.rounded() - position) <= 1e-6 else { throw DGPluginError(code: "test_failure", message: "numeric control emitted off-grid value") }
            }
        }
        guard abs(dgPluginNumericControlValue(1, minimum: 0, maximum: 1, step: 0.3) - 0.9) < 1e-9 else { throw DGPluginError(code: "test_failure", message: "slider exceeded its last valid step") }
        passed += 1
        try accepts("plain text", page([node("text", fields: ["text": .string("hello")])]))
        try accepts("markdown remains data", page([node("markdown", fields: ["text": .string("# heading\n**bold** <script> literal [label](https://example.org)")])]))
        try accepts("multiline text", page([node("multiline", fields: ["value": .string("one\ntwo"), "callbackId": .string("callback.1")])]))
        try accepts("select null option", page([node("select", fields: ["value": .null, "callbackId": .string("callback.1"), "options": .array([.object(["title": .string("none"), "value": .null])])])]))
        let choices: [DGPluginJSON] = (0..<32).map { .object(["title": .string("choice"), "value": .number(Double($0))]) }
        let choicePage = try state(page([node("select", fields: ["value": .number(31), "callbackId": .string("callback.1"), "options": .array(choices)])]))
        guard let options = choicePage.node("node")?.options, options.count == 32, options[31].value == .number(31) else {
            throw DGPluginError(code: "test_failure", message: "select lost the last option with repeated titles")
        }
        passed += 1
        try accepts("opaque local image", page([node("image", fields: ["asset": .string("asset.12345")])]))
        let numeric: [String: DGPluginJSON] = ["value": .number(0.5), "minimum": .number(0), "maximum": .number(1), "step": .number(0.1), "callbackId": .string("callback.2")]
        try accepts("finite slider", page([node("slider", fields: numeric)]))
        try accepts("finite stepper", page([node("stepper", fields: numeric)]))
        try rejects("duplicate ids across containers", page([node("section", id: "parent", fields: ["children": .array([node("text")])]), node("text")]))
        try rejects("unknown native node", page([node("webview")]))
        try rejects("unknown root field", page([], extra: ["url": .string("https://example.org")]))
        try rejects("unknown node field", page([node("text", fields: ["onclick": .string("logout")])]))
        try rejects("text callback", page([node("text", fields: ["callbackId": .string("callback.1")])]))
        try rejects("button without callback", page([node("button")]))
        try rejects("callback identity injection", page([node("button", fields: ["callbackId": .string("../../other")])]))
        try rejects("bidi title", page([node("text", fields: ["title": .string("safe\u{202e}spoof")])]))
        try rejects("control title", page([node("text", fields: ["title": .string("safe\nspoof")])]))
        try rejects("nonstring title", page([node("text", fields: ["title": .number(1)])]))
        try rejects("remote image", page([node("image", fields: ["asset": .string("https://example.org/image.png")])]))
        try rejects("path image", page([node("image", fields: ["asset": .string("assets/private.png")])]))
        try rejects("asset on button", page([node("button", fields: ["asset": .string("asset.1"), "callbackId": .string("callback.1")])]))
        var invalidNumeric = numeric
        invalidNumeric["value"] = .number(0.55)
        try rejects("slider off grid", page([node("slider", fields: invalidNumeric)]))
        invalidNumeric = numeric
        invalidNumeric["step"] = .number(0)
        try rejects("zero numeric step", page([node("stepper", fields: invalidNumeric)]))
        invalidNumeric = numeric
        invalidNumeric["maximum"] = .number(-1)
        try rejects("reversed numeric bounds", page([node("slider", fields: invalidNumeric)]))
        invalidNumeric = numeric
        invalidNumeric["step"] = .number(0.00000000001)
        try rejects("excessive numeric grid", page([node("slider", fields: invalidNumeric)]))
        try rejects("oversized input", page([node("multiline", fields: ["value": .string(String(repeating: "x", count: 4097)), "callbackId": .string("callback.1")])]))
        try rejects("wrong toggle value", page([node("toggle", fields: ["value": .string("true"), "callbackId": .string("callback.1")])]))
        try rejects("nodes count", page((0..<129).map { node("text", id: "node.\($0)") }))
        var nested = node("text", id: "leaf")
        for index in 0..<8 { nested = node("section", id: "depth.\(index)", fields: ["children": .array([nested])]) }
        try rejects("depth limit", page([nested]))
        try rejects("children on action", page([node("button", fields: ["callbackId": .string("callback.1"), "children": .array([])])]))
        try rejects("select undeclared value", page([node("select", fields: ["value": .string("secret"), "callbackId": .string("callback.1"), "options": .array([.object(["title": .string("public"), "value": .string("public")])])])]))
        var active = true
        var callbacks = 0
        var closed = 0
        var sources: [String] = []
        let shared = try DGPluginRenderedState(page: page([
            node("input", id: "field", fields: ["callbackId": .string("callback.shared"), "value": .string("")]),
            node("button", id: "save", fields: ["callbackId": .string("callback.shared")])
        ]), pluginName: "host", validity: { true }, callback: { id, _ in sources.append(id) })
        shared.invoke(shared.nodes[0], value: .string("text"))
        shared.invoke(shared.nodes[1], value: .null)
        precondition(sources == ["field", "save"])
        let live = try DGPluginRenderedState(page: page([node("toggle", fields: ["value": .bool(false), "callbackId": .string("callback.1")])]), pluginName: "host", validity: { active }, onClose: { closed += 1 }, callback: { _, _ in callbacks += 1 })
        let control = live.node("node")!
        live.invoke(control, value: .bool(true))
        active = false
        live.invoke(control, value: .bool(false))
        guard callbacks == 1 else { throw DGPluginError(code: "test_failure", message: "revoked callback was delivered") }
        passed += 1
        live.close()
        live.close()
        guard closed == 1 else { throw DGPluginError(code: "test_failure", message: "close was not exactly once") }
        passed += 1
        var retiredCallbacks = 0
        let retired = try DGPluginRenderedState(page: page([node("toggle", fields: ["value": .bool(false), "callbackId": .string("callback.1")])]), pluginName: "host", validity: { true }, callback: { _, _ in retiredCallbacks += 1 })
        retired.supersede()
        retired.invoke(retired.node("node")!, value: .bool(true))
        guard retiredCallbacks == 0 else { throw DGPluginError(code: "test_failure", message: "superseded page delivered callback") }
        passed += 1
        let markdown = dgPluginMarkdownRuns("# title\n- **bold** and *italic* and `code` [label](https://example.org/private) <script>literal</script>")
        let plain = markdown.map { $0.text }.joined()
        guard plain.contains("title\n• bold"), plain.contains("label"), !plain.contains("https://"), plain.contains("<script>literal</script>"), markdown.contains(where: { $0.style == .heading }), markdown.contains(where: { $0.style == .bold }), markdown.contains(where: { $0.style == .italic }), markdown.contains(where: { $0.style == .code }) else { throw DGPluginError(code: "test_failure", message: "bounded markdown emitted unexpected content or formatting") }
        passed += 1
        let bounded = dgPluginMarkdownRuns(String(repeating: "[", count: 20000)).map { $0.text }.joined()
        guard bounded.utf16.count == 4096 else { throw DGPluginError(code: "test_failure", message: "markdown input was not bounded") }
        passed += 1
        let themed = page([], extra: ["__dgThemeTokens": .object(["accent": .string("green")])])
        try rejects("public schema rejects reserved native theme envelope", themed)
        let envelope = dgPluginNativePageEnvelope(themed)
        guard envelope.accent == "green", envelope.page == page([]) else { throw DGPluginError(code: "test_failure", message: "native theme envelope was not separated") }
        passed += 1
        let unsupported = dgPluginNativePageEnvelope(page([], extra: ["__dgThemeTokens": .object(["accent": .string("#00ff00")])]))
        guard unsupported.accent == nil, unsupported.page == page([]) else { throw DGPluginError(code: "test_failure", message: "arbitrary theme color was accepted") }
        passed += 1
        print("passed \(passed) real declarative schema checks")
    }
}
