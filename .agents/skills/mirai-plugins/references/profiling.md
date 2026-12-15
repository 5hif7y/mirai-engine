# Tracy

The development plugin reads the CPU zones and GPU passes of the
[host](../../mirai-core/references/host.md#the-frame). The built-in
[Profiler](../../mirai-editor/references/panels.md#layout) and
[`profile.*` RPCs](../../mirai-agent-api/references/methods.md#profiling) use the same source.

## `tracy` (`Runtime`)

Client of the [Tracy](https://github.com/wolfpld/tracy) protocol written in Odin: the program
listens and the Tracy GUI (`tracy-profiler`) or `tracy-capture` connect.

- Off except with `MIRAI_TRACY=1`; `MIRAI_TRACY_PORT`, `MIRAI_TRACY_ANY` (all interfaces instead
  of loopback) and `MIRAI_TRACY_NAME` configure it. It announces the port by UDP broadcast while
  it waits.
- On-demand sessions: a GUI that connects late receives the frames counted before, and what
  precedes the session is not recorded. While there is a session, `tracy_frame` (once per
  application frame) requests profiling with `host.profile_request` and sends the frame mark, the
  GPU intervals and the zone trees of each ring whose outer zone finished.
- The zones of a tree come out in stack order, the outer one first; a tree that does not fit in the
  queue is discarded whole.
- Nothing waits on the network: a frame that the socket does not take is completed at the next
  poll, what does not fit in the queue is discarded and counted, and a server that does not
  identify itself in time is cut.
- GPU times arrive in the CPU clock (`rhi.Gpu_Timing`), so the GPU context is born with the two
  clocks equal: Metal calibrated, Vulkan approximate
  ([statistics](../../mirai-rendering/references/frame-graph.md#statistics)).
- `tracy_protocol.odin` mirrors the subset of `TracyProtocol.hpp` and `TracyQueue.hpp` of the
  version that `PROTOCOL_VERSION` names: `Queue_Type` uses their exact positions, zone names are
  copied deduplicated into a fixed pool and each queue frame travels compressed with the LZ4 block
  of `lz4.odin`, the format the Tracy server reads.

The GUI is the official Tracy one, of the protocol's version (`brew install tracy` on macOS; on
Windows x64, the binaries of [5hif7y/tracy](https://github.com/5hif7y/tracy/releases)). It does
not ship with the engine.

## Verification

- `mirai test plugins/tracy/runtime --no-gpu` (LZ4 framing, protocol records, loopback server,
  zone-tree order) and `mirai test host --no-gpu` (`profile_request`). Live GUI capture requires
  the official Tracy client.
