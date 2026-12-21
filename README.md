# tc4mac iPhone plugin (file system sample)

A [tc4mac](https://tc4mac.com) file system plugin: a connected iPhone or iPad
appears as a browsable location — photos, videos, Downloads, Books,
recordings — and its files copy out with F5 like any other files.

## Build and install

On the build Mac (only there):

```
brew install libimobiledevice
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./make-plugin.sh
```

`make-plugin.sh` copies the three libimobiledevice tools the plugin runs
(`afcclient`, `idevice_id`, `ideviceinfo`) and every library they load into the
bundle, rewires them to find each other there, and signs every piece — so the
finished `iPhone.tc4mplugin` runs on a Mac **without Homebrew**. Their licences
travel in `Contents/Resources/ThirdPartyLicenses` (LGPL-2.1 for
libimobiledevice and its companions, Apache-2.0 for OpenSSL; unmodified
upstream builds, source at libimobiledevice.org and openssl.org).

Then **tc4mac ▸ Plugins… ▸ Install…**, and switch it on. Plug in the device;
it browses while locked once it has trusted this Mac in Finder.

## How it reaches the device

Through **AFC**, the file protocol the device speaks on the cable, by driving
the libimobiledevice tools as subprocesses — the same pattern tc4mac's SFTP
backend uses with the system's OpenSSH. A directory lists in ~0.2 s, on
demand, and the whole media tree browses.

(An earlier version used ImageCaptureCore. That is a camera-IMPORT API: it had
to enumerate the entire camera roll before anything browsed, which took minutes
and read as broken.)

The plugin declares no write capability, and tc4mac disables the commands it
cannot honour rather than offering them and failing. That is the lesson worth
taking: **declare what you can actually do.**

## What to look at

- `DeviceTree.swift` — the namespace and the path rules. Pure, so the layout is
  tested without hardware plugged in.
- `AFCSource.swift` — the transport: tools found beside the plugin first, then
  Homebrew during development. A tool whose request is cancelled is killed.
- `IPhoneFileSystem.swift` — the plugin itself, a read-only
  `FileSystemPlugin` (plugin SDK 3). It adopts no write protocol, so the SDK
  declares no write capability. File reads follow the SDK 2 pull protocol:
  tc4mac pulls each chunk only when it has room, and the file is served from
  a temporary download on disk, so neither process ever holds a large video
  in memory.
- `main.swift` — one line: `await IPhonePlugin.server().run()`. The SDK's
  `PluginServer` does the framing, the handshake and the concurrent dispatch.

## Long downloads: keep-alive and cancel

Opening a large video downloads it from the phone first, which can take
minutes. While it runs, `IPhoneFileSystem.openRead` reports the bytes
written so far once a second through `services.progress`:

- when tc4mac granted keep-alive (`.singleReplyKeepAlive`), each report is a
  keep-alive frame, so the request does not time out, and it carries the
  progress;
- when a report answers `false` the user cancelled: the download stops and
  the request ends with `PluginError.cancelled`;
- when tc4mac sends `cancel` for the request (`.requestCancellation`), the
  task is cancelled, the `afcclient` transfer is killed and the temporary
  file is deleted.

The tests prove all three without a phone, including over real pipes
(`PluginServerWireTests`).

## Licence

MIT. See `LICENSE`. The bundled third-party tools keep their own licences —
see `Contents/Resources/ThirdPartyLicenses` in a built bundle.
