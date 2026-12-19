import Foundation
import IPhoneKit

// The plugin process. `PluginServer` (SDK 3) owns the pipe: framing, the
// `hello` handshake, concurrent dispatch, keep-alive frames, the host's
// `cancel`, and cleanup at end of input. The plugin only answers requests,
// in `IPhoneFileSystem`.
await IPhonePlugin.server().run()
exit(0)
