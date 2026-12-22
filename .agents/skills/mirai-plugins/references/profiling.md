# Tracy

The development plugin sends the CPU zones and GPU passes of the
[host](../../mirai-core/references/host.md#the-frame) to the Tracy GUI. The built-in
[Profiler](../../mirai-editor/references/panels.md#layout) and
[`profile.*`](../../mirai-agent-api/references/methods.md#profiling) read the same source.

## `tracy` (`Runtime`)

A client of the [Tracy](https://github.com/wolfpld/tracy) protocol written in Odin: the program
listens and the GUI or `tracy-capture` connects.

- Off unless `MIRAI_TRACY=1`. `MIRAI_TRACY_PORT` and `MIRAI_TRACY_NAME` configure it;
  `MIRAI_TRACY_ANY` listens on all interfaces instead of loopback.
- What came before the session is not recorded. Nothing waits on the network: what does not fit is
  dropped and counted.
- GPU times come in the CPU clock, calibrated on Metal and approximate on Vulkan
  ([statistics](../../mirai-rendering/references/frame-graph.md#statistics)).
- `tracy_protocol.odin` mirrors the version `PROTOCOL_VERSION` names, so use that GUI
  (`brew install tracy` on macOS; [5hif7y/tracy](https://github.com/5hif7y/tracy/releases) on
  Windows x64). It does not ship with the engine.

## Verification

`mirai test plugins/tracy/runtime --no-gpu` and `mirai test host --no-gpu`. A live capture needs the
GUI.
