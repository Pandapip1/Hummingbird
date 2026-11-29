import PluginEngine
import PlatformSupport

// The macOS plugin host: an XPC service with its own sandbox and no entitlements beyond it (no
// network, no files outside its own container), so plugin JavaScript here can reach nothing but
// the app. Info.plist asks launchd for one instance per connection: each plugin's connection gets a
// process of its own, which the app kills when that plugin overruns a deadline.
//
// The app sends one message carrying one end of a socket pair; everything after that is the
// plugin host protocol on that socket (PluginHostChannel), as for the Linux child process.

HelperProcess.serveXPCService(stackSize: 8 << 20) { fd in
    PluginHostServer(channel: PluginHostChannel(readFD: fd, writeFD: fd), engine: JSEngines.makeInProcess()).run()
}
