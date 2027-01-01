import fs from 'node:fs';
import {randomUUID} from 'node:crypto';
import vm from 'node:vm';
import path from 'node:path';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';

const snapshot = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const fixture = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
const root = path.dirname(fileURLToPath(import.meta.url));
const bootstrap = fs.readFileSync(path.resolve(root, '../../DGPluginRuntime/Sources/bootstrap.js'), 'utf8');
const environment = {clientVersion: snapshot.clientVersion, locale: 'en', appearance: 'light', lowPowerMode: false, executionMode: 'normal', ...fixture.environment};
const settingsOnly = environment.executionMode === 'settings';
const settingsMethods = new Set([
  'environment.get', 'settings.get', 'settings.set', 'capabilities.has', 'capabilities.list',
  'storage.get', 'storage.set', 'storage.remove', 'storage.keys', 'ui.command.register',
  'ui.command.unregister', 'ui.render', 'ui.dispose', 'ui.toast', 'assets.image',
  'theme.get', 'theme.contribute', 'theme.clear'
]);
const optional = (snapshot.manifest.optionalPermissions || []).filter(permission =>
  fixture.grantedOptionalPermissions?.some(grant => grant.capability === permission.capability && grant.scope === permission.scope));
const grants = [...snapshot.manifest.permissions, ...optional].filter(grant => !settingsOnly ||
  (grant.capability === 'ui.contribute' && grant.scope === 'settings') ||
  ['storage.local', 'theme.read', 'theme.contribute'].includes(grant.capability));
if (settingsOnly) requireHost(grants.some(grant => grant.capability === 'ui.contribute'), 'permission_denied');
const pluginEnvironment = {...environment};
if (!grants.some(grant => grant.capability === 'theme.read' && grant.scope === 'currentTheme')) delete pluginEnvironment.appearance;
const subscriptions = new Set();
const registered = new Map();
const storage = new Map();
const toasts = [];
let activating = true;
const pages = new Map();
const chatPages = new Set();
const networkCalls = [];
const assets = new Map();
const nativeCalls = [];
const transformRegistrations = new Map();
const transformReplies = new Map();
const eventNames = new Set(['plugin.activated', 'account.contextChanged', 'app.foreground', 'theme.changed', 'locale.changed', 'chat.opened', 'chat.closed', 'composer.changed', 'message.observed']);
let themeTokens = null;
let gesture = false;
let placement = null;
let chatAdapter = false;
let draft = structuredClone(fixture.draft || null);
let revision = 0;
let settings = structuredClone({...Object.fromEntries(Object.entries(snapshot.manifest.settingsSchema?.properties || {}).filter(([, value]) => 'default' in value).map(([key, value]) => [key, value.default])), ...fixture.settings});
const context = vm.createContext(Object.create(null), {codeGeneration: {strings: false, wasm: false}});
const rules = {
  'composer.getActiveDraft': ['composer.read', 'activeComposer', true],
  'composer.replaceSelection': ['composer.transform', 'activeComposer', true],
  'selection.get': ['messages.selection.read', 'activeSelection', true],
  'storage.get': ['storage.local', 'pluginAccount'],
  'storage.set': ['storage.local', 'pluginAccount'],
  'storage.keys': ['storage.local', 'pluginAccount'],
  'storage.remove': ['storage.local', 'pluginAccount'],
  'theme.get': ['theme.read', 'currentTheme'],
  'theme.contribute': ['theme.contribute', 'localTokens'],
  'theme.clear': ['theme.contribute', 'localTokens'],
  'ui.render': ['ui.contribute', 'settings'],
  'ui.dispose': ['ui.contribute', 'settings'],
  'assets.image': ['ui.contribute', 'settings'],
  'network.request': ['network.public', 'declaredOrigins'],
  'messages.read': ['messages.read', 'selectedChats', true],
  'chats.metadata': ['chats.metadata.read', 'selectedChats', true],
  'peers.read': ['peers.read', 'selectedPeers', true],
  'navigation.open': ['navigation.open', 'safeScreens', true],
  'notifications.local': ['notifications.local', 'pluginAccount', true],
  'files.pick': ['files.userSelected', 'selectedFile', true],
  'files.read': ['files.userSelected', 'selectedFile'],
  'translation.request': ['translation.request', 'selectedText', true],
  'messages.prepare': ['messages.sendInteractive', 'chosenRecipient', true],
  'messages.sendInteractive': ['messages.sendInteractive', 'chosenRecipient', true],
  'messages.compose': ['messages.compose', 'chosenRecipient', true],
  'messages.send': ['messages.send', 'chosenRecipient', true],
  'messages.edit': ['messages.edit', 'selectedMessages'],
  'messages.delete': ['messages.delete', 'selectedMessages'],
  'messages.interceptor.register': ['messages.intercept', 'activeComposer'],
  'messages.interceptor.unregister': ['messages.intercept', 'activeComposer'],
  'messages.interceptor.result': ['messages.intercept', 'activeComposer']
};
function requireHost(condition, code) { if (!condition) throw Object.assign(new Error(code), {code}); }
function validateObjectKeys(value) {
  if (!value || typeof value !== 'object') return;
  const keys = Object.keys(value);
  requireHost(new Set(keys.map(key => key.normalize('NFC'))).size === keys.length, 'invalid_argument');
  for (const child of Object.values(value)) validateObjectKeys(child);
}
function updateSettings(patch) {
  requireHost(patch && typeof patch === 'object' && !Array.isArray(patch), 'invalid_argument');
  validateObjectKeys(patch);
  const next = {...settings, ...patch};
  const fields = snapshot.manifest.settingsSchema?.properties || {};
  for (const [key, value] of Object.entries(next)) {
    requireHost(Object.hasOwn(fields, key), 'invalid_argument');
    const field = fields[key];
    if (field.type === 'boolean') {
      requireHost(typeof value === 'boolean', 'invalid_argument');
    } else if (field.type === 'string') {
      requireHost(typeof value === 'string' && [...value].length <= (field.maxLength ?? 4096), 'invalid_argument');
    } else {
      requireHost(Number.isFinite(value) && (field.type !== 'integer' || Number.isInteger(value)) &&
        value >= (field.minimum ?? -Infinity) && value <= (field.maximum ?? Infinity), 'invalid_argument');
    }
    requireHost(!field.enum || field.enum.includes(value), 'invalid_argument');
  }
  requireHost(Buffer.byteLength(JSON.stringify({result: next})) <= 65536, 'quota_exceeded');
  settings = next;
  return null;
}
function validateTransform(slot, input, patch) {
  assert(patch && typeof patch === 'object' && !Array.isArray(patch), 'invalid transform result');
  const keys = Object.keys(patch);
  if (slot === 'outgoing') {
    assert(keys.every(key => ['text', 'cancel'].includes(key)));
    if ('cancel' in patch) assert.equal(typeof patch.cancel, 'boolean');
    if ('text' in patch) {
      assert(typeof patch.text === 'string' && patch.text.length <= 4096);
      assert(patch.text === input.text || /[^ \t\n\u200c]/u.test(patch.text), 'invalid outgoing message text');
    }
    return;
  }
  assert(Buffer.byteLength(JSON.stringify(patch).replaceAll('/', '\\/')) <= 32768);
  function checkIds(ids, allowed) {
    assert(Array.isArray(ids) && new Set(ids).size === ids.length && ids.every(id => allowed.has(id)), 'invalid transform handles');
  }
  if (slot === 'profile') {
    assert.deepEqual(keys, ['hide']);
    checkIds(patch.hide, new Set(input.panes.filter(pane => pane.empty).map(pane => pane.id)));
  } else {
    assert.equal(slot, 'chatList');
    assert(keys.every(key => ['order', 'hidden'].includes(key)));
    const movable = new Set(input.items.filter(item => !item.pinned).map(item => item.handle));
    for (const key of keys) checkIds(patch[key], movable);
  }
}
function validatePage(page) {
  const validated = spawnSync(process.env.PYTHON || 'python', [path.join(root, 'dgplugin.py'), 'validate-ui', '-'], {input: JSON.stringify(page), encoding: 'utf8', timeout: 1000, maxBuffer: 65536});
  requireHost(!validated.error && validated.status !== null, 'validator_unavailable');
  requireHost(validated.status === 0, 'invalid_argument');
}
function host(method, params) {
  if (settingsOnly) {
    if (['ui.transform.register', 'messages.interceptor.register'].includes(method)) return params.id;
    if (['ui.transform.unregister', 'messages.interceptor.unregister', 'events.subscribe', 'events.unsubscribe'].includes(method)) return null;
    if (method === 'ui.command.register' && params.placement !== 'settings') return params.id;
    requireHost(settingsMethods.has(method), 'plugin_disabled');
  }
  const rule = rules[method];
  if (rule) {
    requireHost(grants.some((grant) => grant.capability === rule[0] && grant.scope === rule[1]), 'permission_denied');
    if (rule[2]) requireHost(gesture, 'permission_denied');
  }
  if (method === 'ui.toast') {
    requireHost(grants.some(grant => grant.capability === 'ui.contribute'), 'permission_denied');
    requireHost(typeof params.text === 'string' && params.text.length > 0 && params.text.length <= 512, 'invalid_argument');
    if (activating && (fixture.unavailable?.includes(method) || toasts.length >= 5)) return null;
    requireHost(!fixture.unavailable?.includes(method), 'feature_unavailable');
    requireHost(toasts.length < 5, 'rate_limited');
    toasts.push(params.text);
    return null;
  }
  requireHost(!fixture.unavailable?.includes(method), 'feature_unavailable');
  if (method === 'messages.send') requireHost(chatAdapter && placement !== null, 'scope_denied');
  if (['composer.getActiveDraft', 'composer.replaceSelection', 'selection.get'].includes(method)) requireHost(chatAdapter, 'feature_unavailable');
  if (method === 'ui.command.register') {
    requireHost(typeof params.id === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/.test(params.id) &&
      typeof params.title === 'string' && params.title.length > 0 && params.title.length <= 100 &&
      ['composer', 'selection', 'messageMenu', 'chatToolbar', 'settings'].includes(params.placement), 'invalid_argument');
    requireHost(grants.some((grant) => grant.capability === 'ui.contribute' && grant.scope === params.placement), 'scope_denied');
    assert(!registered.has(params.id), 'duplicate command');
    registered.set(params.id, params);
    return params.id;
  }
  if (method === 'ui.command.unregister') { registered.delete(params.id); return null; }
  if (method === 'ui.render') {
    requireHost(pages.size === 0 || pages.has(params.id), 'feature_unavailable');
    validatePage(params);
    for (const node of walkNodes(params.nodes)) if (node.type === 'image') requireHost(assets.has(node.asset), 'stale_handle');
    if (chatAdapter) chatPages.add(params.id);
    else chatPages.delete(params.id);
    pages.set(params.id, structuredClone(params));
    return params.id;
  }
  if (method === 'ui.dispose') { pages.delete(params.id); chatPages.delete(params.id); return null; }
  if (method === 'theme.contribute') {
    requireHost(Object.keys(params).length === 1 && ['blue', 'green', 'purple', 'orange'].includes(params.accent), 'invalid_argument');
    themeTokens = {accent: params.accent};
    return themeTokens;
  }
  if (method === 'theme.clear') { requireHost(Object.keys(params).length === 0, 'invalid_argument'); themeTokens = null; return null; }
  if (method === 'assets.image') {
    requireHost(typeof params.path === 'string' && params.path.startsWith('assets/') && snapshot.resources?.[params.path] === true, 'invalid_argument');
    for (const [handle, path] of assets) if (path === params.path) return handle;
    requireHost(assets.size < 16, 'invalid_argument');
    const handle = 'asset.' + assets.size;
    assets.set(handle, params.path);
    return handle;
  }
  if (method === 'ui.transform.register' || method === 'messages.interceptor.register') {
    requireHost(params.slot !== 'displayLinks', 'feature_unavailable');
    const outgoing = method === 'messages.interceptor.register';
    requireHost(outgoing ? params.slot === 'outgoing' : grants.some((grant) => grant.capability === 'ui.transform' && grant.scope === params.slot), 'scope_denied');
    requireHost((snapshot.manifest.profile || 'localPrivate') === 'localPrivate' && !transformRegistrations.has(params.id), 'permission_denied');
    transformRegistrations.set(params.id, params);
    return params.id;
  }
  if (method === 'ui.transform.unregister' || method === 'messages.interceptor.unregister') { transformRegistrations.delete(params.id); return null; }
  if (method === 'ui.transform.result' || method === 'messages.interceptor.result') { transformReplies.set(params.requestId, params.value); return null; }
  if (method === 'network.request') {
    requireHost(snapshot.manifest.profile === 'publicNetwork', 'permission_denied');
    requireHost(Object.keys(params).every((key) => ['url', 'method'].includes(key)) && ['GET', 'HEAD'].includes(params.method || 'GET'), 'invalid_argument');
    const url = new URL(params.url);
    requireHost(url.protocol === 'https:' && !url.username && !url.password && !url.hash && !url.port && grants.some((grant) => grant.capability === 'network.public' && grant.origins?.includes(url.origin)), 'scope_denied');
    requireHost(Object.hasOwn(fixture.responses || {}, params.url), 'mock_response_missing');
    networkCalls.push({url: params.url, method: params.method || 'GET'});
    return structuredClone(fixture.responses[params.url]);
  }
  if (['messages.read', 'messages.send', 'messages.edit', 'messages.delete', 'chats.metadata', 'peers.read', 'navigation.open', 'notifications.local', 'files.pick', 'files.read', 'translation.request', 'messages.prepare', 'messages.sendInteractive', 'messages.compose'].includes(method)) {
    requireHost(chatAdapter && Object.hasOwn(fixture.nativeResults || {}, method), 'feature_unavailable');
    if (['messages.read', 'peers.read'].includes(method) || (['messages.edit', 'messages.delete'].includes(method) && !params.handle)) {
      requireHost(placement === 'messageMenu' || (placement === 'selection' && fixture.selection?.source === 'message'), 'scope_denied');
    }
    nativeCalls.push({method, params});
    return structuredClone(fixture.nativeResults[method]);
  }
  if (method === 'composer.getActiveDraft') return draft;
  if (method === 'composer.replaceSelection') {
    requireHost(typeof params.text === 'string', 'invalid_argument');
    requireHost(params.text.length <= 4096, 'quota_exceeded');
    if (params.composer && params.handle) assert.equal(params.composer, params.handle, 'conflicting_handle');
    assert(draft && (params.composer || params.handle) === draft.handle && params.expectedRevision === draft.revision, 'stale_revision');
    params.range ||= draft.selection;
    assert(params.range.start >= 0 && params.range.end >= params.range.start && params.range.end <= draft.text.length, 'invalid_range');
    draft.text = draft.text.slice(0, params.range.start) + params.text + draft.text.slice(params.range.end);
    draft.revision = 'mock-revision-' + ++revision;
    draft.selection = {start: params.range.start + params.text.length, end: params.range.start + params.text.length};
    return null;
  }
  if (method === 'selection.get') return fixture.selection || null;
  if (method === 'settings.get') return settings;
  if (method === 'settings.set') return updateSettings(params.values);
  if (method === 'storage.set') validateObjectKeys(params);
  if (['storage.get', 'storage.set', 'storage.remove'].includes(method)) {
    const key = params.key;
    requireHost(typeof key === 'string' && key.length > 0 && Buffer.byteLength(key) <= 128 && !['__proto__', 'prototype', 'constructor'].includes(key) && ![...storage.keys()].some(existing => existing !== key && existing.normalize('NFC') === key.normalize('NFC')), 'invalid_argument');
  }
  if (method === 'storage.get') return storage.get(params.key) ?? null;
  if (method === 'storage.set') { storage.set(params.key, params.value); return null; }
  if (method === 'storage.remove') { storage.delete(params.key); return null; }
  if (method === 'storage.keys') {
    requireHost(params.after === undefined || (typeof params.after === 'string' && params.after.length > 0 && Buffer.byteLength(params.after) <= 128), 'invalid_argument');
    const compare = (a, b) => Buffer.compare(Buffer.from(a.normalize('NFC')), Buffer.from(b.normalize('NFC')));
    const keys = [...storage.keys()].sort(compare).filter(key => params.after === undefined || compare(key, params.after) > 0);
    const page = keys.slice(0, 64);
    return {keys: page, next: keys.length > page.length ? page.at(-1) : null};
  }
  if (method === 'capabilities.has') return grants.some((grant) => grant.capability === params.capability && (grant.capability !== 'ui.transform' || ['profile', 'chatList'].includes(grant.scope)));
  if (method === 'capabilities.list') {
    const methods = {...rules,
      'capabilities.has': [null], 'capabilities.list': [null], 'environment.get': [null], 'settings.get': [null], 'settings.set': [null],
      'events.subscribe': [null], 'events.unsubscribe': [null],
      'ui.command.register': ['ui.contribute'], 'ui.command.unregister': ['ui.contribute'], 'ui.toast': ['ui.contribute'],
      'ui.transform.register': ['ui.transform'], 'ui.transform.unregister': ['ui.transform'], 'ui.transform.result': ['ui.transform']
    };
    return Object.fromEntries(Object.entries(methods).map(([name, [capability, scope]]) => [name,
      (name !== 'ui.toast' || toasts.length < 5) && (!settingsOnly || settingsMethods.has(name)) && !fixture.unavailable?.includes(name) && (capability === null || grants.some((grant) => grant.capability === capability && (!scope || grant.scope === scope) && (capability !== 'ui.transform' || ['profile', 'chatList'].includes(grant.scope))))
    ]));
  }
  if (method === 'environment.get') return pluginEnvironment;
  if (method === 'theme.get') return {appearance: environment.appearance};
  if (method === 'events.subscribe') { requireHost(eventNames.has(params.name), 'feature_unavailable'); subscriptions.add(params.name); return null; }
  if (method === 'events.unsubscribe') { subscriptions.delete(params.name); return null; }
  throw Object.assign(new Error('feature_unavailable'), {code: 'feature_unavailable'});
}
function* walkNodes(nodes) { for (const node of nodes) { yield node; if (node.children) yield* walkNodes(node.children); } }
let requestCount = 0;
context.__dgNative = (json) => {
  if (Buffer.byteLength(json) > 65536) throw new RangeError('request_limit');
  requestCount++;
  const envelope = JSON.parse(json);
  let response;
  try { response = {result: host(envelope.method, envelope.params)}; }
  catch (error) { response = {error: {code: error.code || 'mock_host_error', message: error.message}}; }
  const responseJSON = JSON.stringify(response);
  vm.runInContext(`__dgReply(${JSON.stringify(envelope.id)}, JSON.parse(${JSON.stringify(responseJSON)}))`, context, {timeout: 250});
};
vm.runInContext(bootstrap, context, {timeout: 250});
vm.runInContext(`__dgConfigure(${JSON.stringify(pluginEnvironment)})`, context, {timeout: 250});
const modules = new Map();
function load(name) {
  assert(typeof name === 'string' && name.endsWith('.js') && Object.hasOwn(snapshot.files, name), 'module_not_found');
  if (modules.has(name)) return modules.get(name);
  const module = new vm.SourceTextModule(snapshot.files[name], {context, identifier: name});
  modules.set(name, module);
  return module;
}
const entry = load(snapshot.manifest.entry || 'main.js');
await entry.link((specifier, referencing) => {
  const parent = referencing.identifier.slice(0, referencing.identifier.lastIndexOf('/') + 1);
  return load(specifier.startsWith('./') ? parent + specifier.slice(2) : specifier);
});
await entry.evaluate({timeout: 250});
await vm.runInContext('__dgActivate()', context, {timeout: 250});
if (!settingsOnly) {
  const events = ['plugin.activated', 'account.contextChanged', 'app.foreground'].filter(name => subscriptions.has(name));
  for (const name of events) {
    if (!subscriptions.has(name)) continue;
    const data = name === 'plugin.activated' ? {} : {active: true};
    const payload = {id: randomUUID(), timestamp: Date.now() / 1000, version: 1, data};
    await vm.runInContext('__dgDispatch("event", ' + JSON.stringify({name, payload}) + ')', context, {timeout: 250});
  }
}
activating = false;
for (const command of fixture.commands || []) {
  assert(registered.has(command), 'command_not_registered');
  gesture = true;
  placement = registered.get(command).placement;
  chatAdapter = ['composer', 'chatToolbar', 'selection', 'messageMenu'].includes(placement);
  try { await vm.runInContext(`__dgDispatch("command", ${JSON.stringify({id: command})})`, context, {timeout: 250}); }
  finally { gesture = false; placement = null; chatAdapter = false; }
}
for (const event of fixture.uiEvents || []) {
  const page = pages.get(event.page);
  const node = page && [...walkNodes(page.nodes)].find((item) => item.id === event.node);
  assert(node?.callbackId, 'callback_not_registered');
  chatAdapter = chatPages.has(event.page);
  gesture = true;
  try { await vm.runInContext(`__dgDispatch("ui", ${JSON.stringify({id: node.callbackId, value: event.value})})`, context, {timeout: 250}); }
  finally { gesture = false; chatAdapter = false; }
}
for (const [index, transform] of (fixture.transforms || []).entries()) {
  assert(transformRegistrations.has(transform.id), 'transform_not_registered');
  const requestId = 'mock-transform-' + index;
  await vm.runInContext(`__dgDispatch("transform", ${JSON.stringify({id: transform.id, input: transform.input, requestId})})`, context, {timeout: 250});
  const patch = transformReplies.get(requestId);
  validateTransform(transformRegistrations.get(transform.id).slot, transform.input, patch);
  assert.deepEqual(patch, transform.expectedPatch);
}
if ('maxRequests' in fixture) assert(requestCount <= fixture.maxRequests, `expected at most ${fixture.maxRequests} requests, received ${requestCount}`);
if ('expectedText' in fixture) assert.equal(draft?.text, fixture.expectedText);
if ('expectedToasts' in fixture) assert.deepEqual(toasts, fixture.expectedToasts);
if ('expectedNetworkCalls' in fixture) assert.deepEqual(networkCalls, fixture.expectedNetworkCalls);
if ('expectedNativeCalls' in fixture) assert.deepEqual(nativeCalls, fixture.expectedNativeCalls);
if ('expectedSettings' in fixture) assert.deepEqual(settings, fixture.expectedSettings);
if ('expectedPages' in fixture) assert.deepEqual([...pages.keys()], fixture.expectedPages);
if ('expectedTheme' in fixture) assert.deepEqual(themeTokens, fixture.expectedTheme);
if ('expectedPageNodes' in fixture) for (const [id, text] of Object.entries(fixture.expectedPageNodes)) assert.equal([...pages.values()].flatMap((page) => [...walkNodes(page.nodes)]).find((node) => node.id === id)?.text, text);
process.stdout.write(JSON.stringify({passed: true, commands: [...registered.keys()], transforms: [...transformRegistrations.keys()], draft, toasts, pages: [...pages.values()], networkCalls, nativeCalls}));
