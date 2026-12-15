# Network Play scenarios

With the multiplayer plugin, replace `start` with `network`. The editor runs the server and
each client in a separate world. Each `play.step` advances all peers together. `params.player`
selects the peer that receives input, drives, evaluates `until`, checks state or captures an image.
Player 0 is the server and the default target. Clients are numbered 1 through `clients` (1 to 3).
The server has one local seat unless `dedicated` is true, when it has none. `latency_ms` adds 0 to
500 ms each way. Use a bounded wait for replicated state before driving a client.

```json
{"network": {"clients": 2, "dedicated": true, "latency_ms": 35}, "steps": [
  {"method": "play.step", "params": {"player": 1, "for": 300, "until": [
    {"storage": "Network", "field": "role", "compare": "Equal", "value": "Client"}]}},
  {"method": "play.step", "params": {"player": 1, "for": 30, "keys": ["W"]}},
  {"method": "play.check", "params": {"player": 2, "conditions": [
    {"storage": "Network", "field": "role", "compare": "Equal", "value": "Client"}]}}
]}
```

Run the file with `mirai play test` like a solo scenario. Network scenarios cannot use
`--rollback`. A failure reports the selected peer and its tick.
