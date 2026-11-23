# macRC API v1

TLS 1.2+, ECDSA P-256, default port 8443. Clients pin SHA-256 of full DER certificate (64 hex characters) independently obtained from the Mac. All routes except health and pairing require `Authorization: Bearer <token>`. Tokens are random 256-bit secrets, hashed at rest, never placed in URLs. JSON errors: `{error:string}`; body/frame maximum 64 KiB. Times RFC3339 UTC; unavailable fields null.

## Pairing

New clients first capture the TLS leaf from a connection to the chosen address and abort the probe before sending HTTP. The pairing exchange uses a separate session pinned to that candidate leaf. A candidate becomes trusted only after the user confirms that the codes match on the phone and approves on the Mac.

1. Generate a random 32-byte nonce and encode it in lowercase hex. Send `POST /api/v1/pair` with `{name,os,identifier,commitment}`, where commitment is the lowercase hex SHA-256 of the nonce string. The host returns 202 `{id,status:"committed"}`.
2. Send `POST /api/v1/pair/{id}/verify` with `{nonce}`. The host verifies the commitment and begins native approval. Both devices independently hash the UTF-8 string `macrc-pair-v1:<certificate fingerprint>:<id>:<nonce>`, interpret the first four bytes as an unsigned big-endian integer, and display it modulo one million, padded to six digits. The phone uses its observed TLS leaf fingerprint and the host uses the fingerprint of its configured certificate.
3. After confirming the match locally, the phone polls `GET /api/v1/pair/{id}` with the unguessable 256-bit ID. Pending returns 202, denial returns 403, and missing or expired requests return 404. After Mac approval, 200 returns `{token,device_id,network}` once. The token is issued at collection. Network contains the hostname and interfaces `{name,ip,mac,broadcast}`.

Requests expire after 120 seconds. The host limits requests by source IP and allows four concurrent attempts. Existing clients can omit `commitment` to receive the original random code and `pending` status. Those clients use their manually pinned certificate before initiating pairing.

## Routes

* `GET /health` -> `{ok:true}`.
* `GET /api/v1/state` -> `{system,hardware,quotas}`. System: battery_percent, charging, thermal, soc_temperature_celsius, cpu_percent, memory_used_gb, memory_total_gb, uptime_seconds, network, top_processes. Hardware: status (`ready|locked|display_asleep`), volume, muted, brightness, input_devices/output_devices `{id,name}`, input_device/output_device, media `{title,artist,playing}`, accessibility, unlock_available. Unreachable is client-derived. `thermal` is the macOS thermal pressure category. Optional `soc_temperature_celsius` is the mean of readable Apple Silicon SoC temperature probes, or of its numbered PMU die probes if no dedicated SoC probes return readings. The field is absent when readings are unavailable.
* `GET /api/v1/processes?sort=cpu|memory&search=...` -> `[{pid,name,cpu_percent,memory_mb,user}]`.
* `POST /api/v1/processes/{pid}/kill` `{force:false}` -> SIGTERM; true -> SIGKILL. Same-user only, PID >1, excludes host processes.
* `GET /api/v1/clipboard` -> `{text}`; POST same body (32 KiB maximum).
* `GET /api/v1/quotas` -> `[{provider,available,source,error,updated_at,five_hour,weekly,started_at,expires_at,estimated}]`. Window `{used_percent,remaining_percent,resets_at,reset_estimated?}` or null. Optional `groups: [{name,five_hour,weekly}]` preserves Antigravity model budgets; its top-level windows summarize Gemini models. Relative CLI reset labels set `reset_estimated:true`.
* `POST /api/v1/quotas/refresh` -> fresh observations; ten-minute background cache while active.
* `POST /api/v1/quotas/{codex|antigravity}/start` -> 202 `{status:"starting"}`. Real minimal CLI prompt; per-provider concurrent starts rejected. Countdown/error broadcast later. Estimated timer persists across daemon restart.
* `POST /api/v1/command` -> validated frame below, `{ok:true}` response.

## WebSocket

`GET /api/v1/ws` with bearer header and same pin. Server `{type:"state",data:<state>}` every 2s and `{type:"quotas",data:[...]}` on refresh/start. Commands carry optional id; ack `{type:"ack",id,ok:true}` or `{type:"error",id,error}`. Ping/pong failure >1.5s switches reserve; reconnect reauthenticates and resumes primary preference. Slider frames throttled 10Hz, motion/scroll ~60Hz. Token revocation disconnects peers.

Compact JSON commands:

* `{type:"move",dx,dy,sensitivity,acceleration}`; finite deltas +/-2000, sensitivity 0.1–5, acceleration 0–2.
* `{type:"click",button:"left|right"}`; `{type:"scroll",dx,dy}`.
* `{type:"text",text}` max 4096 UTF-8 bytes; `{type:"key",key:"backspace|return|escape|c|v|w|q|space",modifiers:["cmd|shift|alt|ctrl"]}`.
* `{type:"volume|brightness",value}` 0–1; `{type:"mute",enabled}`.
* `{type:"audio_device",direction:"input|output",device:"CoreAudio numeric id"}`.
* `{type:"media",action:"play_pause|next|previous"}`.
* `{type:"power",action:"lock|unlock|sleep|wake|reboot|shutdown"}`.

## Local IPC and discovery

Menu bridge Unix stream socket `/tmp/macrc.sock` (configurable). Newline request `{type,...}` -> `{ok:true,data:...}` or `{ok:false,error}`. 0600, same-UID peer checks. Admin data-dir `admin.sock`, same restrictions: `info`, `keys.list`, `keys.create` with label, `keys.revoke` with id. Never exposed over HTTPS. API keys grant same remote privileges as paired devices. Bonjour `_macrc._tcp` advertised by Menu app; discovery never grants trust.

Clients use primary and reserve plus synchronized interface IPs, TCP timeout 1.5s (pair/refresh body deadlines longer). WoL uses standard 102-byte magic packet to synchronized interface broadcasts plus inferred primary/reserve /24 broadcasts. Actual wake depends on hardware/network/OS support. iOS widgets/intents share credentials through App Group/Keychain; Android system integrations use private app preferences.


## Machine-readable schemas and retry rules

[OpenAPI 3.1](openapi.json) defines REST routes and bearer authentication. [JSON Schema](protocol.schema.json) defines commands, client/server frames, state, processes, quota windows and pairing messages. The Go validator also enforces UTF-8 byte limits.

Clients attach a stable `X-Request-ID` to each POST across address retries. Authenticated mutations cache their acknowledgement for two minutes; a retry does not execute the action twice. Reusing the ID with a different request returns 409. Limit: 256 recent requests. WebSocket frames do not retry an uncertain input action automatically.

Android uses application `{type:"ping",id:"uuid"}` / `{type:"pong",id:"uuid"}` heartbeats with a 1.5s deadline. Native WebSocket ping/pong is also supported. Quotas include `triggering` and optional `trigger_error`; mobile system actions poll until a successful `started_at` arrives before scheduling their local notification. Provider failure never creates a new timer. Timers and observation data are separate.

The bridge defaults to `/tmp/macrc.sock` as specified; launch the menu app with `MACRC_SOCKET` for a different path. The daemon accepts the corresponding `--socket` flag. Socket files are owner-only and peers must have the same UID.
