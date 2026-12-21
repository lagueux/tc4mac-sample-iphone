# Changelog

## Unreleased

Built against tc4mac-plugin-sdk 3.0.0 (`from: "3.0.0"`).

- Renamed the built plugin bundle from `iPhone.tcplugin` to
  `iPhone.tc4mplugin` (and bundled icon from `tcplugin.icns` to
  `tc4mplugin.icns`) to match tc4mac's `.tc4mplugin` extension cutover;
  bundled `libimobiledevice` tools, libraries, third-party licenses, and
  signing are preserved unchanged.
- The hand-written frame loop, `hello` reply and dispatch in `main.swift`
  are gone. The plugin is now `IPhoneFileSystem`, a `FileSystemPlugin`
  served by the SDK's `PluginServer`.
- Capabilities are no longer declared by hand. The plugin adopts no write
  protocol, so the handshake still declares none (`0`). Plugin id, display
  name and the manifest are unchanged.
- Long downloads report progress once a second through
  `PluginHostServices.progress`, which is a keep-alive frame when tc4mac
  grants it. A report answered `false`, or a `cancel` from tc4mac, stops
  the download, kills `afcclient` and deletes the temporary file.
- `DeviceSource.download` now writes to a file the caller names
  (`download(onDevice:at:to:)`), so the plugin can watch it grow.
- Wire differences that come from `PluginServer`: a listing arrives as one
  batch followed by an empty final reply instead of a single final reply,
  the `hello` reply carries `sdkVersion`, and a `readChunk` with a
  `maxBytes` of 0 or less is refused instead of read as 1 byte.

## Before this changelog

Built against tc4mac-plugin-sdk 2.0.0: AFC transport, pulled chunked reads,
bundled libimobiledevice tools.
