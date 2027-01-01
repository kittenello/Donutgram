# donutgram plugin sdk

start with the plugin documentation at [docs.forktg.surf](https://docs.forktg.surf), also linked from the about screen. types, strict schemas, examples and local tooling are in this directory. native installer, broker and runtime remain authoritative.

`tools/dgplugin.py validate-ui page.json` checks native page structure, UTF16 limits and relational numeric/select constraints beyond portable JSON Schema. `test <example> <fixture>` checks reviewed pure example logic with passive native/network fixtures; it is not an iOS or sandbox test.

mock fixtures use the repository app version by default. override `environment.clientVersion` for another version. use `environment.executionMode` set to `"settings"` for a local settings session with a settings grant. list approved optional permissions as `{ "capability": "storage.local", "scope": "pluginAccount" }` entries in `grantedOptionalPermissions`. the mock accepts only declared pairs. chat adapter fixtures require a chat command. run selected-message actions from `messageMenu` or a message selection.

`api.environment.get()` includes `appearance` only with the `theme.read` permission for `currentTheme`. the same applies in settings sessions.

`message.observed` carries the selected message. if the full event exceeds 64 KiB after JSON encoding, its data includes a shortened text and `textTruncated: true`.

startup toasts are best effort. a missing or closed screen or a full notice quota suppresses the toast without interrupting activation. check `api.capabilities.list()` for current availability.

save changes during normal operation. the host can stop the runtime immediately on a permission change, disable, or app suspension. there is no shutdown callback.

settings schema fields stay editable while a plugin is disabled. opening a custom settings page starts a temporary local settings session: `api.environment.get()` reports `executionMode: "settings"`. register settings commands in `activate()` before doing work that requires normal execution. this session can use local storage, settings, packaged images and its own native UI as far as the plugin would hold them if it were turned on now: its required permissions and the optional ones the user granted, never a declined optional one. it cannot access chats, send messages or make network requests. chat commands, transforms and event subscriptions remain inactive. it does not enable the plugin or persist extra permission grants, and stops when its settings screen closes. like every runtime it also stops while the app is in the background or in power saving; while the screen is still open, a new session starts when the app returns, so register settings commands on every activation and render pages again from a command.
