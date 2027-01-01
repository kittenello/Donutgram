import copy
import base64
import hashlib
import importlib.util
import io
import json
import os
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

SDK = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("dgplugin", SDK / "tools/dgplugin.py")
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

class SDKTests(unittest.TestCase):
    def test_composer_scope_does_not_grant_settings_methods(self):
        with tempfile.TemporaryDirectory() as temporary:
            plugin = Path(temporary) / "plugin"
            fixture = Path(temporary) / "fixture.json"
            tool.create(plugin, "dev.example.scope")
            fixture.write_text("{}")
            (plugin / "main.js").write_text('const _plugin="donutgram"; export default definePlugin({async activate(api){const m=await api.capabilities.list();if(m["ui.render"]||m["assets.image"]||!m["ui.toast"])throw Error("wrong scope")}});')
            self.assertTrue(tool.mock_test(plugin, fixture)["passed"])

    def test_permission_reason_display_controls(self):
        grant = self.manifest["permissions"][0]
        grant["reason"] = "first\nsecond"
        tool.manifest(self.manifest)
        for control in [*range(1, 9), *range(127, 160), *range(0x202a, 0x202f), *range(0x2066, 0x206a)]:
            grant["reason"] = "a" + chr(control) + "b"
            with self.assertRaises(tool.ValidationError):
                tool.manifest(self.manifest)

    def test_granted_origins_must_be_usable_by_network_policy(self):
        metadata = tool.read_package(SDK / "examples/public-repository")[0]
        grant = next(p for p in metadata["permissions"] if p["capability"] == "network.public")
        for host in ["a..b.org", "a.-b.org", "a.b-.org", "a.test", "a.onion", "a.alt", "a.arpa", "a.invalid", "[broken", "x" * 64 + ".org", ("x" * 62 + ".") * 4 + "org"]:
            grant["origins"] = ["https://" + host]
            with self.subTest(host=host), self.assertRaises(tool.ValidationError):
                tool.manifest(metadata)

    def test_mock_native_command_descriptors(self):
        target = self.directory / "commands"
        tool.create(target, "dev.example.commands")
        (target / "main.js").write_text("""const _plugin="donutgram"; definePlugin({async activate(api){
            for (const [id,title,placement] of [["my action","x"],["a".repeat(65),"x"],["a",""],["a","x".repeat(101)],["a","x","unknown"],["a","x","settings"]]) {
                try { await api.commands.register({id,title,placement:placement || "composer",run(){}}) }
                catch(e) { if(e.code === (placement==="settings" ? "scope_denied" : "invalid_argument")) continue; throw e }
                throw Error("invalid descriptor accepted")
            }
            await api.commands.register({id:"a".repeat(64),title:"x".repeat(100),placement:"composer",run(){}})
        }});""", encoding="utf-8")
        self.assertTrue(tool.mock_test(target, self.single("{}", "fixture.json"))["passed"])

    def test_mock_storage_key_limits_and_cursor(self):
        target = self.directory / "storage"
        tool.create(target, "dev.example.storage")
        manifest = {**self.manifest, "permissions": [{"capability": "storage.local", "scope": "pluginAccount", "reason": "test"}]}
        (target / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        (target / "main.js").write_text(r"""const _plugin="donutgram"; definePlugin({async activate({storage}){
            for (const key of ["","__proto__","prototype","constructor","\u00e9".repeat(65)]) {
                const actions = [()=>storage.set(key,1),()=>storage.get(key),()=>storage.remove(key)];
                for(const action of actions) {
                    try { await action() } catch(e) { if(e.code==="invalid_argument") continue; throw e }
                    throw Error("invalid storage key accepted")
                }
            }
            for(const key of ["\u00e9".repeat(64),"\ue000","\ud800\udc00"]) await storage.set(key,1);
            for(let i=0;i<63;i++)await storage.set("k"+i,1);
            const keys=await storage.keys();
            if(keys.length!==66||keys.slice(-2).join("")!=="\ue000\ud800\udc00")throw Error("wrong cursor order")
        }});""", encoding="utf-8")
        self.assertTrue(tool.mock_test(target, self.single("{}", "fixture.json"))["passed"])

    def test_static_json_whitespace(self):
        for space in ["\u00a0", "\v", "\f", "\u2029"]:
            for raw in [space + "{}", "{}" + space]:
                with self.assertRaises(tool.ValidationError):
                    tool.decode_json(raw)
        self.assertEqual(tool.decode_json(" \r\n\t{} ")[0], {})

    def test_manifest_number_token_limit(self):
        for token in ["1" * 65, "1." + "0" * 63, "1e+" + "0" * 62]:
            with self.assertRaises(tool.ValidationError):
                tool.single_manifest('const _plugin="donutgram";const manifest={"n":' + token + '};')
            self.assertIsNotNone(tool.decode_json(token[:-1], metadata=True))

    def test_mock_pages_use_current_python(self):
        target = self.directory / "python"
        tool.create(target, "dev.example.python")
        manifest = target / "manifest.json"
        manifest.write_text(manifest.read_text().replace('"scope": "composer"', '"scope": "settings"'))
        (target / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){await api.ui.render({id:"page",title:"Test",nodes:[]})}});')
        previous = os.environ.get("PYTHON")
        try:
            os.environ["PYTHON"] = str(self.directory / "missing-python")
            self.assertTrue(tool.mock_test(target, self.single('{"expectedPages":["page"]}', "fixture.json"))["passed"])
        finally:
            if previous is None:
                os.environ.pop("PYTHON", None)
            else:
                os.environ["PYTHON"] = previous

    def test_mock_activation_events_precede_commands(self):
        target = self.directory / "events"
        tool.create(target, "dev.example.events")
        (target / "main.js").write_text("""const _plugin="donutgram"; definePlugin({async activate(api){
            const seen=[];
            await api.events.on("plugin.activated",async e=>{
                seen.push(e.version);
                await api.commands.register({id:"check",title:"Check",placement:"composer",run:()=>api.ui.toast(seen.join(","))})
            });
            await api.events.on("account.contextChanged",e=>seen.push("account="+e.data.active));
            await api.events.on("app.foreground",e=>seen.push("foreground="+e.data.active))
        }});""", encoding="utf-8")
        fixture = {"commands":["check"],"expectedToasts":["1,account=true,foreground=true"]}
        self.assertTrue(tool.mock_test(target, self.single(json.dumps(fixture), "fixture.json"))["passed"])

    def test_mock_startup_notices_are_best_effort(self):
        target = self.directory / "notices"
        tool.create(target, "dev.example.notices")
        (target / "main.js").write_text("""const _plugin="donutgram"; definePlugin({async activate(api){
            for(let i=0;i<6;i++)await api.ui.toast("startup");
            if((await api.capabilities.list())["ui.toast"])throw Error("notice still available");
            await api.events.on("plugin.activated",()=>api.ui.toast("event"));
            await api.commands.register({id:"check",title:"check",placement:"composer",async run(){
                try { await api.ui.toast("command") }
                catch(e) { if(["rate_limited","feature_unavailable"].includes(e.code))return; throw e }
                throw Error("command notice should fail")
            }})
        }});""", encoding="utf-8")
        for unavailable in [[], ["ui.toast"]]:
            fixture = {"commands":["check"],"unavailable": unavailable,"expectedToasts":[] if unavailable else ["startup"]*5}
            self.assertTrue(tool.mock_test(target, self.single(json.dumps(fixture), "fixture.json"))["passed"])

    def test_mock_environment(self):
        with tempfile.TemporaryDirectory() as temporary:
            plugin = Path(temporary) / "plugin"
            fixture = Path(temporary) / "fixture.json"
            tool.create(plugin, "dev.example.env")
            path = plugin / "manifest.json"
            manifest = json.loads(path.read_text(encoding="utf-8"))
            manifest["permissions"][0]["scope"] = "settings"
            path.write_text(json.dumps(manifest))
            for mode in ("normal", "settings"):
                fixture.write_text(json.dumps({} if mode == "normal" else {"environment": {"executionMode": mode}}))
                (plugin / "main.js").write_text('const _plugin = "donutgram";\ndefinePlugin({async activate(api){if((await api.environment.get()).executionMode!=="' + mode + '")throw Error("wrong mode")}});')
                self.assertTrue(tool.mock_test(plugin, fixture)["passed"])

    def test_mock_client_version_matches_app_and_respects_fixture(self):
        target = self.directory / "version"
        tool.create(target, "dev.example.version")
        versions = SDK.parents[1] / "versions.json"
        current = json.loads(versions.read_text(encoding="utf-8"))["app"] if versions.is_file() else "13.2"
        for environment, expected in [({}, current), ({"clientVersion": "23.1.4"}, "23.1.4")]:
            with self.subTest(environment=environment):
                fixture = self.single(json.dumps({"environment": environment, "expectedToasts": [expected]}), "version.json")
                (target / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){await api.ui.toast((await api.environment.get()).clientVersion)}});')
                self.assertTrue(tool.mock_test(target, fixture)["passed"])

    def test_environment_theme_permission(self):
        with tempfile.TemporaryDirectory() as temporary:
            plugin = Path(temporary) / "plugin"
            fixture = Path(temporary) / "fixture.json"
            tool.create(plugin, "dev.example.theme")
            path = plugin / "manifest.json"
            manifest = json.loads(path.read_text(encoding="utf-8"))
            manifest["permissions"][0]["scope"] = "settings"
            path.write_text(json.dumps(manifest))
            for granted in (False, True):
                if granted:
                    manifest["permissions"].append({"capability": "theme.read", "scope": "currentTheme", "reason": "read appearance"})
                    path.write_text(json.dumps(manifest))
                check = "env.appearance !== 'dark'" if granted else "'appearance' in env"
                (plugin / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){const env=await api.environment.get();if(' + check + ')throw Error("wrong appearance")}});')
                for mode in ("normal", "settings"):
                    fixture.write_text(json.dumps({"environment": {"executionMode": mode, "appearance": "dark"}}))
                    self.assertTrue(tool.mock_test(plugin, fixture)["passed"])

    def test_manifest_size_before_and_after_pack(self):
        with tempfile.TemporaryDirectory() as temporary:
            plugin = Path(temporary) / "plugin"
            output = Path(temporary) / "plugin.dgplugin"
            tool.create(plugin, "dev.example.limit")
            path = plugin / "manifest.json"
            path.write_bytes(path.read_bytes().ljust(131072))
            tool.pack(plugin, output)
            tool.read_package(output)
            path.write_bytes(path.read_bytes() + b" ")
            with self.assertRaises(tool.ValidationError):
                tool.pack(plugin, output)
            with zipfile.ZipFile(output, "w") as archive:
                for file in plugin.iterdir():
                    archive.write(file, file.name)
            with self.assertRaisesRegex(tool.ValidationError, "manifest limit"):
                tool.read_package(output)

    def test_manifest_schema_limits_match_packaging(self):
        properties = json.loads((SDK / "schemas/manifest.schema.json").read_text(encoding="utf-8"))["properties"]
        fields = properties["settingsSchema"]["properties"]["properties"]["additionalProperties"]["properties"]
        self.assertEqual(properties["author"]["properties"]["name"]["minLength"], 1)
        self.assertEqual(fields["description"]["maxLength"], 512)
        self.assertEqual(fields["maxLength"]["minimum"], 1)
        self.assertEqual((fields["enum"]["minItems"], fields["enum"]["maxItems"]), (1, 32))

    def test_integer_settings_require_a_reachable_value(self):
        field = {"type": "integer", "title": "count", "minimum": 0.2, "maximum": 0.8}
        self.manifest["settingsSchema"] = {"type": "object", "properties": {"count": field}}
        with self.assertRaisesRegex(tool.ValidationError, "no integer"):
            tool.manifest(self.manifest)
        field["maximum"] = 1
        tool.manifest(self.manifest)

    def test_default_reply_boundary(self):
        manifest = json.loads((SDK / "examples/templates/manifest.json").read_text(encoding="utf-8"))
        fields = {f"a{i}": {"title": "a", "type": "string", "default": "a" * 4096} for i in range(16)}
        manifest["settingsSchema"]["properties"] = fields
        size = len(json.dumps({"result": {k: v["default"] for k, v in fields.items()}}, separators=(",", ":")))
        fields["a0"]["default"] = "a" * (4096 - (size - 65536))
        tool.manifest(manifest)
        fields["a0"]["default"] += "a"
        with self.assertRaises(tool.ValidationError):
            tool.manifest(manifest)

    def test_message_automation_uses_separate_grants_and_exact_requests(self):
        with tempfile.TemporaryDirectory() as temporary:
            target = Path(temporary)
            scopes = {"messages.intercept": "activeComposer", "messages.send": "chosenRecipient", "messages.edit": "selectedMessages", "messages.delete": "selectedMessages"}
            metadata = {"kind": "donutgram.plugin", "schemaVersion": 1, "id": "dev.example.message-tools", "name": "message tools", "version": "1.0.0", "description": "explicit message automation", "apiVersion": "^1.0.0", "permissions": [{"capability": capability, "scope": scope, "reason": "explicit automation"} for capability, scope in scopes.items()]}
            metadata["permissions"].extend({"capability": "ui.contribute", "scope": scope, "reason": "message command"} for scope in ("composer", "settings", "messageMenu"))
            (target / "manifest.json").write_text(json.dumps(metadata), encoding="utf-8")
            (target / "main.js").write_text("""
                const _plugin = "donutgram";
                definePlugin({async activate(api) {
                    const expectDenial = async (label, code) => {
                        try { await api.messages.send({text: label}); throw Error("expected denial"); }
                        catch (error) { if (error.code !== code) throw error; }
                    };
                    await api.messages.beforeSend({id: "command"}, input => input.text === ".testdonut" ? {text: "replacement"} : {});
                    await expectDenial("background", "permission_denied");
                    await api.commands.register({id: "send", title: "Send", placement: "composer", run: () => api.messages.send({text: "sent"})});
                    await api.commands.register({id: "settings", title: "Settings", placement: "settings", run: () => expectDenial("settings", "scope_denied")});
                    await api.commands.register({id: "modify", title: "Modify", placement: "messageMenu", async run() {
                        await api.messages.edit({text: "edited"});
                        await api.messages.delete();
                    }});
                }});
                """, encoding="utf-8")
            fixture = {
                "commands": ["settings", "modify", "send"],
                "transforms": [{"id": "command", "input": {"text": ".testdonut", "cancelled": False}, "expectedPatch": {"text": "replacement"}}],
                "nativeResults": {"messages.send": {"status": "queued"}, "messages.edit": {"status": "edited"}, "messages.delete": {"status": "deletionRequested"}},
                "expectedNativeCalls": [
                    {"method": "messages.edit", "params": {"text": "edited"}},
                    {"method": "messages.delete", "params": {}},
                    {"method": "messages.send", "params": {"text": "sent"}},
                ],
            }
            fixture_path = target / "fixture.json"
            fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
            self.assertTrue(tool.mock_test(target, fixture_path)["passed"])
            metadata["profile"] = "publicNetwork"
            (target / "manifest.json").write_text(json.dumps(metadata), encoding="utf-8")
            with self.assertRaises(tool.ValidationError):
                tool.read_package(target)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        self.manifest = json.loads((SDK / "examples/quiet-links/manifest.json").read_text(encoding="utf-8-sig"))

    def tearDown(self):
        self.temp.cleanup()

    def single(self, content, name="test.donut.js"):
        target = self.directory / name
        target.write_text(content, encoding="utf-8")
        return target

    def zip(self, files, name="test.dgplugin"):
        target = self.directory / name
        with zipfile.ZipFile(target, "w") as archive:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                for key, value in files:
                    archive.writestr(key, value)
        return target

    def base_files(self):
        return [("manifest.json", json.dumps(self.manifest)), ("main.js", 'const _plugin = "donutgram"; definePlugin({activate(){}});')]

    def test_static_header_requires_identifier_boundaries(self):
        for source in ['const_plugin="donutgram";', 'const _plugin="donutgram";constmanifest={};']:
            with self.subTest(source=source), self.assertRaises(tool.ValidationError):
                tool.single_manifest(source)
        with self.assertRaises(tool.ValidationError):
            tool.read_package(self.zip([("manifest.json", json.dumps(self.manifest)), ("main.js", 'const_plugin="donutgram";')]))

    def test_uppercase_javascript_extension_requires_utf8(self):
        for invalid in [b'\xff', b'bad\x00source']:
            with self.subTest(invalid=invalid), self.assertRaises(tool.ValidationError):
                tool.read_package(self.zip(self.base_files() + [("broken.JS", invalid)]))

    def test_mock_capability_list_matches_grants_and_availability(self):
        target = self.directory / "capabilities"
        target.mkdir()
        metadata = copy.deepcopy(self.manifest)
        metadata["permissions"] = [{"capability": "storage.local", "scope": "pluginAccount", "reason": "test"}]
        (target / "manifest.json").write_text(json.dumps(metadata), encoding="utf-8")
        (target / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){const list=await api.capabilities.list(); if(!list["storage.get"]||list["messages.send"]||list["network.request"]||list["theme.get"]||!list["settings.get"]||!list["capabilities.list"]||await api.capabilities.has("messages.send")) throw Error("wrong capabilities");}});', encoding="utf-8")
        fixture = self.directory / "capabilities.json"
        fixture.write_text(json.dumps({"unavailable": ["theme.get"]}), encoding="utf-8")
        self.assertTrue(tool.mock_test(target, fixture)["passed"])
        source = target / "main.js"
        source.write_text(source.read_text(encoding="utf-8").replace('!list["storage.get"]', 'list["storage.get"]'), encoding="utf-8")
        fixture.write_text(json.dumps({"unavailable": ["storage.get"]}), encoding="utf-8")
        self.assertTrue(tool.mock_test(target, fixture)["passed"])

    def test_mock_resolves_exact_installed_module_paths(self):
        target = self.directory / "modules"
        tool.create(target, "dev.example.modules")
        (target / "lib").mkdir()
        (target / "lib/helper.js").write_text('import "./leaf.js"; import "root.js";')
        (target / "lib/leaf.js").write_text('export const leaf = 1;')
        (target / "root.js").write_text('export const root = 1;')
        main = target / "main.js"
        source = main.read_text()
        fixture = self.single("{}", "modules.json")
        for path in ["./lib/helper.js", "lib/helper.js", "./lib/../root.js", "./lib/./helper.js", "./lib//helper.js", "/root.js", "../root.js"]:
            with self.subTest(path=path):
                main.write_text(source.replace("export default", f'import "{path}"; export default'))
                if path in ("./lib/helper.js", "lib/helper.js"):
                    self.assertTrue(tool.mock_test(target, fixture)["passed"])
                else:
                    with self.assertRaisesRegex(tool.ValidationError, "module_not_found"):
                        tool.mock_test(target, fixture)

    def test_examples_and_mock_host(self):
        for name in ["quiet-links", "templates", "selected-text", "public-repository", "native-controls", "profile-empty", "unread-first", "message-tools"]:
            with self.subTest(example=name):
                metadata, files = tool.read_package(SDK / "examples" / name)
                self.assertGreater(len(files), 0)
                capability = "ui.transform" if name in {"profile-empty", "unread-first"} else "ui.contribute"
                self.assertTrue(any(permission["capability"] == capability for permission in metadata["permissions"]))
                result = tool.mock_test(SDK / "examples" / name, SDK / "tests" / (name + ".json"))
                self.assertTrue(result["passed"])

    def page(self, nodes=None):
        return {"id": "page", "title": "page", "nodes": nodes or [{"type": "text", "id": "text", "text": "safe"}]}

    def test_repeated_asset_uses_one_handle(self):
        import shutil
        plugin = self.directory / "reuse"
        shutil.copytree(SDK / "examples/native-controls", plugin)
        (plugin / "main.js").write_text("""
            const _plugin = "donutgram";
            export default definePlugin({async activate(api) {
                const handles = new Set();
                for (let i = 0; i < 20; i++) handles.add(await api.assets.image({path:"assets/sample.png"}));
                if (handles.size !== 1) throw Error("duplicate asset");
            }});
        """, encoding="utf-8")
        fixture = self.directory / "assets.json"
        fixture.write_text("{}")
        self.assertTrue(tool.mock_test(plugin, fixture)["passed"])

    def test_oversized_replacements_leave_the_draft_unchanged(self):
        link = "https://example.com/?utm_source=abc&keep=" + "a" * 4100
        for name, command, original, settings, notice in [
            ("quiet-links", "clean-selected-link", link, {}, "очищенная ссылка слишком длинная для вставки"),
            ("templates", "insert-template", "original", {"template": "\U00010348" * 2049}, "шаблон слишком длинный для вставки")
        ]:
            draft = {"handle": "draft", "revision": "1", "text": original, "selection": {"start": 0, "end": len(original)}}
            fixture = {"commands": [command], "settings": settings, "draft": draft, "expectedText": original, "expectedToasts": [notice]}
            self.assertTrue(tool.mock_test(SDK / "examples" / name, self.single(json.dumps(fixture), "length.json"))["passed"])

    def test_mock_requires_dispose_before_another_page(self):
        target = self.directory / "pages"
        tool.create(target, "dev.example.pages")
        path = target / "manifest.json"
        manifest = json.loads(path.read_text(encoding="utf-8"))
        manifest["permissions"][0]["scope"] = "settings"
        path.write_text(json.dumps(manifest), encoding="utf-8")
        (target / "main.js").write_text("""
            const _plugin = "donutgram";
            export default definePlugin({async activate(api){
                const show = id => api.ui.render({id, title:id, nodes:[{type:'text',id:'text',text:id}]});
                await show('one');
                await show('one');
                try { await show('two'); throw Error('second page opened'); }
                catch (e) { if (e.code !== 'feature_unavailable') throw e; }
                await api.ui.dispose({id:'one'});
                await show('two');
            }});
        """, encoding="utf-8")
        fixture = self.single(json.dumps({"expectedPages": ["two"]}), "pages.json")
        self.assertTrue(tool.mock_test(target, fixture)["passed"])

    def test_mock_rejects_bad_settings_without_partial_writes(self):
        target = self.directory / "settings"
        target.mkdir()
        manifest = tool.read_package(SDK / "examples/native-controls")[0]
        (target / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        (target / "main.js").write_text("""
            const _plugin = "donutgram";
            export default definePlugin({async activate(api){
                await api.settings.set({count: 3});
                for (const bad of [{label:'x'.repeat(201)}, {mode:'bad'}, {count:0.5}, {level:2}, {extra:1}, {enabled:1}]) {
                    try { await api.settings.set({enabled:false, ...bad}); throw Error('accepted'); }
                    catch (e) { if (e.code !== 'invalid_argument') throw e; }
                }
                const values = await api.settings.get();
                if (values.count !== 3 || !values.enabled) throw Error('partial write');
            }});
        """, encoding="utf-8")
        self.assertTrue(tool.mock_test(target, self.single("{}", "settings.json"))["passed"])

    def test_native_controls_restore_rejected_label(self):
        source = SDK / "examples/native-controls"
        fields = tool.read_package(source)[0]["settingsSchema"]["properties"]
        values = {key: field["default"] for key, field in fields.items()}
        events = [{"page": "controls", "node": "label", "value": "a" * 201},
                  {"page": "controls", "node": "notice", "value": None}]
        fixture = {"commands": ["show-controls"], "uiEvents": events, "expectedSettings": values,
                   "expectedToasts": ["подпись не может быть длиннее 200 символов", "не все изменения сохранены"]}
        result = tool.mock_test(source, self.single(json.dumps(fixture), "rejected.json"))
        controls = next(node for node in result["pages"][0]["nodes"] if node["id"] == "controls")
        self.assertEqual(next(node["value"] for node in controls["children"] if node["id"] == "label"), values["label"])

    def test_native_controls_callbacks_preserve_schema_values(self):
        result = tool.mock_test(SDK / "examples/native-controls", SDK / "tests/native-controls.json")
        page = result["pages"][0]
        self.assertEqual(tool.ui_page(page), page)
        self.assertEqual({node["type"] for node in page["nodes"]}, {"markdown", "section", "list", "button", "image"})
        controls = next(node for node in page["nodes"] if node["id"] == "controls")["children"]
        self.assertEqual({node["type"] for node in controls}, {"toggle", "input", "multiline", "slider", "stepper", "select"})

    def test_native_controls_keep_label_but_filter_display_controls(self):
        source = SDK / "examples/native-controls"
        label = "foo\u200dbar\u200b\u00ad"
        fields = tool.read_package(source)[0]["settingsSchema"]["properties"]
        values = {key: field["default"] for key, field in fields.items()}
        values["label"] = label
        for changes in [{"settings": values}, {"uiEvents": [{"page": "controls", "node": "label", "value": label}]}]:
            fixture = {"commands": ["show-controls"], "expectedSettings": values,
                       "expectedPageNodes": {"saved": "подпись: foobar"}, **changes}
            self.assertTrue(tool.mock_test(source, self.single(json.dumps(fixture), "label.json"))["passed"])

    def test_native_controls_do_not_render_on_every_note_edit(self):
        changes = [{"page": "controls", "node": "note", "value": "a" * length} for length in range(1, 181)]
        changes.append({"page": "controls", "node": "accent", "value": "orange"})
        source = SDK / "examples/native-controls"
        fields = tool.read_package(source)[0]["settingsSchema"]["properties"]
        expected = {key: field["default"] for key, field in fields.items()}
        expected.update(note="a" * 180, accent="orange")
        fixture = {"commands": ["show-controls"], "uiEvents": changes, "maxRequests": 190,
                   "expectedTheme": {"accent": "orange"}, "expectedSettings": expected}
        result = tool.mock_test(source, self.single(json.dumps(fixture), "edits.json"))
        controls = next(node for node in result["pages"][0]["nodes"] if node["id"] == "controls")["children"]
        values = {control["id"]: control["value"] for control in controls}
        self.assertEqual(values["note"], "a" * 180)
        self.assertEqual(values["accent"], "orange")
        self.assertTrue(values["enabled"])

    def test_public_repository_is_data_only_and_handles_unavailability(self):
        source = SDK / "examples/public-repository"
        result = tool.mock_test(source, SDK / "tests/public-repository.json")
        self.assertEqual(result["networkCalls"], [{"url": "https://api.github.com/repos/madler/zlib", "method": "GET"}])
        self.assertEqual(result["draft"], None)
        fixture = {"commands": ["repository-summary"], "unavailable": ["network.request"], "expectedNetworkCalls": [], "expectedPages": [], "expectedToasts": ["публичная сеть недоступна в этой сборке"]}
        target = self.directory / "unavailable.json"
        target.write_text(json.dumps(fixture), encoding="utf-8")
        self.assertTrue(tool.mock_test(source, target)["passed"])

    def test_mock_settings_session_disables_network_and_chat_registrations(self):
        fixture = {"environment": {"executionMode": "settings"}, "commands": ["repository-summary"],
                   "expectedNetworkCalls": [], "expectedPages": [], "expectedToasts": ["публичная сеть недоступна в этой сборке"]}
        path = self.single(json.dumps(fixture), "settings.json")
        self.assertTrue(tool.mock_test(SDK / "examples/public-repository", path)["passed"])
        source = self.directory / "session"
        tool.create(source, "dev.example.session")
        manifest = source / "manifest.json"
        metadata = json.loads(manifest.read_text())
        metadata["permissions"].extend([
            {"capability": "ui.contribute", "scope": "settings", "reason": "page"},
            {"capability": "ui.transform", "scope": "profile", "reason": "transform"},
            {"capability": "composer.read", "scope": "activeComposer", "reason": "draft"}
        ])
        metadata["optionalPermissions"] = [{"capability": "storage.local", "scope": "pluginAccount", "reason": "save"}]
        manifest.write_text(json.dumps(metadata))
        (source / "main.js").write_text("""
            const _plugin = "donutgram";
            definePlugin({async activate(api) {
                const methods = await api.capabilities.list();
                if (methods['events.subscribe'] || methods['composer.getActiveDraft'] || await api.capabilities.has('composer.read')) throw Error('chat available');
                await api.events.on('chat.opened', () => {});
                await api.transforms.register({id:'empty',slot:'profile'}, () => ({hide:[]}));
                await api.commands.register({id:'chat',title:'Chat',placement:'composer',run(){}});
                await api.commands.register({id:'local',title:'Local',placement:'settings',async run(){
                    try { await api.composer.getActiveDraft(); throw Error('read allowed'); }
                    catch (e) { if (e.code !== 'plugin_disabled') throw e; }
                    await api.ui.toast(methods['storage.set'] ? 'granted' : 'denied');
                }});
            }});
        """)
        for allowed in (False, True):
            path.write_text(json.dumps({"environment": {"executionMode": "settings"}, "commands": ["local"],
                "grantedOptionalPermissions": metadata["optionalPermissions"] if allowed else [],
                "expectedToasts": ["granted" if allowed else "denied"]}))
            result = tool.mock_test(source, path)
            self.assertEqual(result["commands"], ["local"])
            self.assertEqual(result["transforms"], [])

    def test_mock_settings_command_cannot_use_chat_adapter(self):
        source = self.directory / "context"
        tool.create(source, "dev.example.context")
        manifest = source / "manifest.json"
        metadata = json.loads(manifest.read_text())
        metadata["permissions"][0]["scope"] = "settings"
        metadata["permissions"].extend([
            {"capability": "messages.read", "scope": "selectedChats", "reason": "message"},
            {"capability": "composer.read", "scope": "activeComposer", "reason": "draft"}
        ])
        manifest.write_text(json.dumps(metadata))
        (source / "main.js").write_text("""
            const _plugin = "donutgram";
            definePlugin({async activate(api) {
                const check = async () => {
                    for (const read of [api.messages.read, api.composer.getActiveDraft]) {
                        try { await read(); throw Error('unexpected chat access'); }
                        catch (e) { if (e.code !== 'feature_unavailable') throw e; }
                    }
                };
                const callback = api.ui.callback(check);
                await api.commands.register({id:'local',title:'Local',placement:'settings',async run(){
                    await check();
                    await api.ui.render({id:'page',title:'Page',nodes:[{id:'check',type:'button',title:'Check',callbackId:callback.id}]});
                }});
            }});
        """)
        path = self.single(json.dumps({"commands": ["local"], "uiEvents": [{"page":"page","node":"check","value":None}],
            "nativeResults": {"messages.read": []}, "expectedNativeCalls": []}), "context.json")
        self.assertTrue(tool.mock_test(source, path)["passed"])

    def test_public_network_mock_denies_undeclared_origin(self):
        source = self.directory / "network"
        source.mkdir()
        example = SDK / "examples/public-repository"
        (source / "manifest.json").write_bytes((example / "manifest.json").read_bytes())
        (source / "main.js").write_text((example / "main.js").read_text(encoding="utf-8").replace("https://api.github.com/repos/madler/zlib", "https://example.org/private"), encoding="utf-8")
        with self.assertRaises(tool.ValidationError):
            tool.mock_test(source, SDK / "tests/public-repository.json")

    def test_page_size_reserves_the_native_envelope(self):
        page = {"id": "page", "title": "page", "nodes": [
            {"id": "i" + str(i), "type": "text", "text": "a" * 4096} for i in range(16)
        ]}
        page["nodes"][-1]["text"] = "a" * 3300
        tool.ui_page(page)
        page["nodes"][-1]["text"] = "a" * 3470
        self.assertEqual(len(json.dumps(page, separators=(",", ":"))), 65530)
        with self.assertRaisesRegex(tool.ValidationError, "request envelope"):
            tool.ui_page(page)

    def test_mock_rejects_invalid_patches_even_if_expected(self):
        for slot, data, patch in [
            ("outgoing", {"text": "test", "cancelled": False}, {"text": " "}),
            ("chatList", {"items": [{"handle": "a", "pinned": True}]}, {"hidden": ["a"]}),
            ("profile", {"panes": [{"id": "files", "empty": False}]}, {"hide": ["files"]}),
        ]:
            with self.subTest(slot=slot):
                source = self.directory / slot
                tool.create(source, "dev.example.badpatch")
                path = source / "manifest.json"
                metadata = json.loads(path.read_text())
                capability, scope = ("messages.intercept", "activeComposer") if slot == "outgoing" else ("ui.transform", slot)
                metadata["permissions"].append({"capability": capability, "scope": scope, "reason": "test"})
                path.write_text(json.dumps(metadata))
                body = "await api.transforms.register({id:'bad',slot:'" + slot + "'},()=>(" + json.dumps(patch) + "))"
                (source / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){' + body + '}});')
                fixture = self.single(json.dumps({"transforms": [{"id": "bad", "input": data, "expectedPatch": patch}]}), slot + ".json")
                with self.assertRaisesRegex(tool.ValidationError, "invalid outgoing|invalid transform handles"):
                    tool.mock_test(source, fixture)

    def test_transform_examples_keep_pinned_handles_and_live_panes(self):
        profile = tool.mock_test(SDK / "examples/profile-empty", SDK / "tests/profile-empty.json")
        self.assertEqual(profile["transforms"], ["hide-empty-panes"])
        sort = tool.mock_test(SDK / "examples/unread-first", SDK / "tests/unread-first.json")
        self.assertEqual(sort["transforms"], ["unread-first"])
        fixture = json.loads((SDK / "tests/unread-first.json").read_text())
        fixture["settings"]["hideRead"] = False
        fixture["transforms"][0]["expectedPatch"]["hidden"] = []
        target = self.directory / "no-filter.json"
        target.write_text(json.dumps(fixture), encoding="utf-8")
        self.assertTrue(tool.mock_test(SDK / "examples/unread-first", target)["passed"])

    def test_optional_private_scope_cannot_enter_network_profile(self):
        metadata = json.loads((SDK / "examples/public-repository/manifest.json").read_text())
        metadata["optionalPermissions"] = [{"capability": "ui.transform", "scope": "chatList", "reason": "sort"}]
        with self.assertRaises(tool.ValidationError):
            tool.manifest(metadata)

    def test_native_bootstrap_adapter_methods_send_exact_parameters(self):
        target = self.directory / "native-adapters"
        target.mkdir()
        permissions = [{"capability": "ui.contribute", "scope": "messageMenu", "reason": "command"}]
        for capability in ["messages.read", "chats.metadata.read", "peers.read", "files.userSelected", "messages.compose", "messages.sendInteractive", "translation.request", "navigation.open"]:
            permissions.append({"capability": capability, "scope": tool.SCOPES[capability][0], "reason": "explicit fixture operation"})
        metadata = {"kind": "donutgram.plugin", "schemaVersion": 1, "id": "dev.example.native-fixture", "name": "native fixture", "version": "1.0.0", "description": "reviewed mock adapter calls", "apiVersion": "^1.0.0", "permissions": permissions}
        (target / "manifest.json").write_text(json.dumps(metadata), encoding="utf-8")
        (target / "main.js").write_text('const _plugin="donutgram"; export default definePlugin({async activate(api){await api.commands.register({id:"test",title:"test",placement:"messageMenu",async run(){await api.messages.read();await api.chats.metadata();await api.peers.read();const file=await api.files.pick();await api.files.read({handle:file.handle});const prepared=await api.actions.messages.prepare({text:"shown text"});await api.actions.messages.sendInteractive({handle:prepared.handle});await api.actions.messages.compose({text:"draft"});await api.translation.request({targetLanguage:"ru"});await api.navigation.open({screen:"plugins"});}})}});', encoding="utf-8")
        methods = [("messages.read", {}), ("chats.metadata", {}), ("peers.read", {}), ("files.pick", {}), ("files.read", {"handle": "file.1"}), ("messages.prepare", {"text": "shown text"}), ("messages.sendInteractive", {"handle": "preview.1"}), ("messages.compose", {"text": "draft"}), ("translation.request", {"targetLanguage": "ru"}), ("navigation.open", {"screen": "plugins"})]
        results = {method: None for method, _ in methods}
        results["files.pick"] = {"handle": "file.1", "name": "selected.txt", "size": 1}
        results["messages.prepare"] = {"handle": "preview.1", "recipient": "opaque", "text": "shown text", "expiresIn": 45}
        fixture = {"commands": ["test"], "nativeResults": results, "expectedNativeCalls": [{"method": method, "params": params} for method, params in methods]}
        fixture_path = self.directory / "native-fixture.json"
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        self.assertTrue(tool.mock_test(target, fixture_path)["passed"])

    def test_ui_rejects_unknown_fields_wrong_node_shape_and_unsafe_assets(self):
        invalid = [
            {"type": "html", "id": "bad"},
            {"type": "text", "id": "bad", "url": "https://example.org"},
            {"type": "text", "id": "bad", "callbackId": "callback.1"},
            {"type": "button", "id": "bad"},
            {"type": "toggle", "id": "bad", "value": 1, "callbackId": "callback.1"},
            {"type": "input", "id": "bad", "value": [], "callbackId": "callback.1"},
            {"type": "text", "id": "bad", "children": []},
            {"type": "image", "id": "bad", "asset": "https://example.org/a.png"},
            {"type": "image", "id": "bad", "asset": "assets/icon.png"},
            {"type": "text", "id": "bad", "asset": "asset.1"},
            {"type": "text", "id": "bad", "minimum": 0},
        ]
        for node in invalid:
            with self.subTest(node=node), self.assertRaises(tool.ValidationError):
                tool.ui_page(self.page([node]))

    def test_ui_numeric_bounds_alignment_and_scalar_selects(self):
        base = {"type": "slider", "id": "level", "minimum": -1, "maximum": 1, "step": 0.1, "value": 0.3, "callbackId": "callback.1"}
        tool.ui_page(self.page([base]))
        for changes in [{"maximum": -1}, {"step": 0}, {"step": 3}, {"step": 1e-9}, {"value": 0.35}, {"value": 2}, {"minimum": -1e10}, {"value": True}, {"value": float("inf")}]:
            with self.subTest(changes=changes), self.assertRaises(tool.ValidationError):
                tool.ui_page(self.page([{**base, **changes}]))
        select = {"type": "select", "id": "choice", "callbackId": "callback.2", "options": [{"title": "none", "value": None}, {"title": "number", "value": 1}]}
        tool.ui_page(self.page([select]))
        tool.ui_page(self.page([{**select, "value": 1.0}]))
        for changes in [{"value": True}, {"value": "1"}, {"options": []}, {"options": [{"title": "bad", "value": {"a": 1}}]}]:
            with self.subTest(changes=changes), self.assertRaises(tool.ValidationError):
                tool.ui_page(self.page([{**select, **changes}]))

    def test_ui_total_depth_uniqueness_utf16_and_encoded_limits(self):
        tool.ui_page(self.page([{"type": "text", "id": "n" + str(index)} for index in range(128)]))
        with self.assertRaises(tool.ValidationError):
            tool.ui_page(self.page([{"type": "text", "id": "n" + str(index)} for index in range(129)]))
        leaf = {"type": "text", "id": "leaf"}
        for depth in range(6):
            leaf = {"type": "section", "id": "section" + str(depth), "children": [leaf]}
        tool.ui_page(self.page([leaf]))
        with self.assertRaises(tool.ValidationError):
            tool.ui_page(self.page([{"type": "section", "id": "too-deep", "children": [leaf]}]))
        with self.assertRaises(tool.ValidationError):
            tool.ui_page(self.page([{"type": "section", "id": "same", "children": [{"type": "text", "id": "same"}]}]))
        tool.ui_page({**self.page(), "title": "😀" * 100})
        with self.assertRaises(tool.ValidationError):
            tool.ui_page({**self.page(), "title": "😀" * 101})
        for title in ["bad\nline", "bad\u202ename", "bad\u0000name"]:
            with self.assertRaises(tool.ValidationError):
                tool.ui_page({**self.page(), "title": title})
        with self.assertRaises(tool.ValidationError):
            tool.ui_page(self.page([{"type": "text", "id": "long", "text": "😀" * 2049}]))
        with self.assertRaises(tool.ValidationError):
            tool.ui_page(self.page([{"type": "text", "id": "long" + str(index), "text": "a" * 4096} for index in range(17)]))

    def test_mock_and_ui_pipes_use_utf8_with_legacy_stdio(self):
        env = dict(os.environ, PYTHONIOENCODING="cp1251", PYTHONUTF8="0")
        script = [sys.executable, str(SDK / "tools/dgplugin.py")]
        page = {"id": "p", "title": "test", "nodes": [{"id": "n", "type": "text", "text": "a\u200db"}]}
        result = subprocess.run([*script, "validate-ui", "-"], env=env, capture_output=True,
                                input=json.dumps(page, ensure_ascii=False).encode("utf-8"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid ui control character", json.loads(result.stderr)["error"])
        result = subprocess.run([*script, "test", str(SDK / "examples/selected-text"), str(SDK / "tests/selected-text.json")],
                                env=env, capture_output=True, check=True)
        self.assertEqual(json.loads(result.stdout)["toasts"], ["слов: 2, символов: 11"])

    def test_validate_ui_cli_and_schema_declare_native_constraints(self):
        target = self.directory / "page.json"
        target.write_text(json.dumps(self.page()), encoding="utf-8")
        result = subprocess.run([sys.executable, str(SDK / "tools/dgplugin.py"), "validate-ui", str(target)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["nativeValidationRequired"])
        schema = json.loads((SDK / "schemas/ui.schema.json").read_text())
        self.assertEqual(set(schema["$defs"]["node"]["properties"]["type"]["enum"]), tool.UI_TYPES)
        self.assertEqual(schema["properties"]["title"]["maxLength"], 200)
        self.assertEqual(schema["x-nativeConstraints"]["maximumTotalNodes"], 128)
        self.assertEqual(schema["x-nativeConstraints"]["maximumNodeDepth"], 6)

    def test_shared_native_page_validation_fixture_contract(self):
        fixtures = json.loads((SDK / "tests/ui-validation-cases.json").read_text())
        for fixture in fixtures:
            with self.subTest(case=fixture["name"]):
                if fixture["valid"]:
                    self.assertEqual(tool.ui_page(fixture["page"]), fixture["page"])
                else:
                    with self.assertRaises(tool.ValidationError):
                        tool.ui_page(fixture["page"])

    def test_compatibility_reports_advisory_availability_and_no_signature_attestation(self):
        package = self.zip(self.base_files() + [("signature.json", '{"algorithm":"Ed25519","publicKey":"unverified","signature":"unverified"}')])
        result = subprocess.run([sys.executable, str(SDK / "tools/dgplugin.py"), "compatibility", str(package)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["signatureVerification"], "native_installer_required")
        self.assertTrue(report["requiresRuntimeAvailabilityCheck"])
        self.assertNotIn("availableCapabilities", report)
        self.assertEqual(report["availabilitySource"], "native capabilities.list at runtime")

    def test_cross_tool_canonical_bytes_match_published_vectors(self):
        module_spec = importlib.util.spec_from_file_location("signature_fixture", SDK / "tools/signature_fixture.py")
        reference = importlib.util.module_from_spec(module_spec)
        module_spec.loader.exec_module(reference)
        fixture = json.loads((SDK / "tests/signature-canonical-v1.json").read_text(encoding="utf-8"))
        for vector in fixture["vectors"]:
            encoded = reference.canonical(vector["value"])
            self.assertEqual(encoded, base64.b64decode(vector["base64"]))
            self.assertEqual(hashlib.sha256(encoded).hexdigest(), vector["sha256"])
        for invalid in [float("nan"), float("inf")]:
            with self.assertRaises(ValueError):
                reference.canonical(invalid)

    def test_mock_rejects_unproduced_events_and_unattached_display_links(self):
        target = self.directory / "reserved"
        target.mkdir()
        metadata = {**self.manifest, "id": "dev.example.reserved", "permissions": [{"capability": "ui.contribute", "scope": "settings", "reason": "report fixture results"}, {"capability": "ui.transform", "scope": "displayLinks", "reason": "reserved fixture only"}]}
        (target / "manifest.json").write_text(json.dumps(metadata), encoding="utf-8")
        (target / "main.js").write_text('const _plugin="donutgram"; definePlugin({async activate(api){for(const name of ["plugin.activated","account.contextChanged","app.foreground","theme.changed","locale.changed","chat.opened","chat.closed","composer.changed","message.observed"]) await (await api.events.on(name,()=>{})).dispose(); for(const name of ["app.background","powerSaving.changed","plugin.deactivating","message.edited","message.deleted","selection.changed","network.reachabilityChanged"]){try{await api.events.on(name,()=>{});throw Error("accepted unsupported event")}catch(e){if(e.code!=="feature_unavailable") throw e}}try{await api.transforms.register({id:"reserved",slot:"displayLinks"},()=>({labels:[]}));throw Error("accepted unavailable transform")}catch(e){if(e.code!=="feature_unavailable") throw e}await api.ui.toast("unavailable contracts rejected")}});', encoding="utf-8")
        fixture = self.directory / "reserved.json"
        fixture.write_text(json.dumps({"expectedToasts": ["unavailable contracts rejected"]}), encoding="utf-8")
        self.assertTrue(tool.mock_test(target, fixture)["passed"])

    def test_pack_single_file_round_trip(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            tool.create(root / "example", "dev.example.single")
            manifest = json.loads((root / "example/manifest.json").read_text(encoding="utf-8"))
            manifest["name"] = "пример"
            source = root / "example.donut.js"
            source.write_text('const _plugin = "donutgram";\nconst manifest = ' + json.dumps(manifest) + ';\nexport default definePlugin(manifest, {activate(){}});', encoding="utf-8")
            output = root / "example.dgplugin"
            tool.pack(source, output)
            metadata, files = tool.read_package(output)
            self.assertEqual(metadata, manifest)
            self.assertEqual(files["main.js"], source.read_bytes())
            self.assertEqual(json.loads(files["manifest.json"]), manifest)

    def test_create_and_deterministic_pack(self):
        directory = self.directory / "generated"
        tool.create(directory, "dev.example.generated")
        first, second = self.directory / "a.dgplugin", self.directory / "b.dgplugin"
        tool.pack(directory, first)
        tool.pack(directory, second)
        self.assertEqual(first.read_bytes(), second.read_bytes())
        self.assertEqual(tool.read_package(first)[0]["id"], "dev.example.generated")
        with self.assertRaises(tool.ValidationError):
            tool.create(directory, "dev.example.generated")

    def test_quiet_links_preserves_text_after_unicode_whitespace(self):
        for separator in ["\u00a0", "\u2003", "\u2028", "\u202f", "\u3000"]:
            text = "https://example.org/?utm_source=test" + separator + "keep"
            fixture = {"draft": {"handle": "draft", "revision": "r1", "text": text, "selection": {"start": 0, "end": len(text)}}, "commands": ["clean-selected-link"], "expectedText": text}
            with self.subTest(separator=separator):
                path = self.single(json.dumps(fixture), "separator.json")
                self.assertTrue(tool.mock_test(SDK / "examples/quiet-links", path)["passed"])

    def test_quiet_links_preserves_nontracking_query_bytes(self):
        text = "https://example.test/?%75tm_source=x&ok=%ZZ&%ZZ=x#fragment"
        fixture = {"draft": {"handle": "draft", "revision": "r1", "text": text, "selection": {"start": 0, "end": len(text)}}, "commands": ["clean-selected-link"], "expectedText": "https://example.test/?ok=%ZZ&%ZZ=x#fragment"}
        fixture_path = self.directory / "query.json"
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        self.assertTrue(tool.mock_test(SDK / "examples/quiet-links", fixture_path)["passed"])

    def test_preview_never_runs_body(self):
        text = 'const _plugin = "donutgram"; const manifest = ' + json.dumps(self.manifest) + '; throw new Error("must not execute");'
        metadata, files = tool.read_package(self.single(text))
        self.assertEqual(metadata["id"], self.manifest["id"])

    def test_expressions_getters_spread_and_duplicates_rejected(self):
        invalid = ['{"kind": getKind()}', '{get kind(){return "donutgram.plugin"}}', '{...other}', '{"kind":"a","kind":"b"}', '{"__proto__":{}}', '{"constructor":{}}']
        for literal in invalid:
            with self.subTest(literal=literal), self.assertRaises(tool.ValidationError):
                tool.read_package(self.single('const _plugin = "donutgram"; const manifest = ' + literal + ';'))

    def test_ordinary_javascript_is_not_plugin(self):
        with self.assertRaises(tool.ValidationError):
            tool.read_package(self.single("throw 1;", "plain.js"))
        with self.assertRaises(tool.ValidationError):
            tool.read_package(self.single('const _plugin = "other";'))

    def test_profile_and_permission_denial(self):
        value = copy.deepcopy(self.manifest)
        value["permissions"].append({"capability": "network.public", "scope": "declaredOrigins", "reason": "network", "origins": ["https://example.com"]})
        with self.assertRaises(tool.ValidationError):
            tool.manifest(value)
        value["profile"] = "publicNetwork"
        with self.assertRaises(tool.ValidationError):
            tool.manifest(value)
        value = copy.deepcopy(self.manifest)
        value["permissions"].append(value["permissions"][0])
        with self.assertRaises(tool.ValidationError):
            tool.manifest(value)
        value = copy.deepcopy(self.manifest)
        value["permissions"][0]["capability"] = "account.logout"
        with self.assertRaises(tool.ValidationError):
            tool.manifest(value)

    def test_runtime_size_and_case_bounds(self):
        for extra in [[("large.js", "x" * (1024 * 1024 + 1))], [("MAIN.js", "a")], [(f"modules/{index}.js", "a") for index in range(128)]]:
            with self.subTest(extra=extra[0][0]), self.assertRaises(tool.ValidationError):
                tool.read_package(self.zip(self.base_files() + extra))

    def test_traversal_links_duplicates_and_nested_archives(self):
        for name in ["../escape.js", "/escape.js", "assets/b.zip", "main.js"]:
            with self.subTest(name=name), self.assertRaises(tool.ValidationError):
                tool.read_package(self.zip(self.base_files() + [(name, "test")]))
        with self.assertRaises(tool.ValidationError):
            tool.safe_path("a\\b.js")
        symlink = zipfile.ZipInfo("link.js")
        symlink.create_system = 3
        symlink.external_attr = (stat.S_IFLNK | 0o777) << 16
        with self.assertRaises(tool.ValidationError):
            tool.read_package(self.zip(self.base_files() + [(symlink, "main.js")]))

    def test_local_header_mismatch(self):
        target = self.zip(self.base_files())
        data = bytearray(target.read_bytes())
        struct.pack_into("<I", data, 18, 1)
        target.write_bytes(data)
        with self.assertRaises(tool.ValidationError):
            tool.read_package(target)

    def test_cli_error_is_json(self):
        target = self.single('const _plugin = "donutgram"; const manifest = {"x": alert(1)};')
        result = subprocess.run([sys.executable, str(SDK / "tools/dgplugin.py"), "validate", str(target)], text=True, capture_output=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("error", json.loads(result.stderr))
        self.assertNotIn("Traceback", result.stderr)

    def test_deep_json_rejected(self):
        with self.assertRaises(tool.ValidationError):
            tool.decode_json("[" * 30 + "0" + "]" * 30)

if __name__ == "__main__":
    unittest.main()
