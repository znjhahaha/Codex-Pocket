# Pocket wire v1

Single-user product, no OpenAI/ChatGPT login. Native provider configuration and credentials remain on Windows. All application JSON below travels ONLY inside inner TLS between Android and Windows. The relay sees only TLS records and routing metadata. Version/capability differences must remain explicit.

## Outer opaque relay
- WSS URLs: `/v1/tunnel/{room}/helper` and `/v1/tunnel/{room}/phone`.
- `Authorization: Bearer <role token>` header. Never query-string credentials.
- Relay config has room ID, SHA256 hex of helper token, SHA256 hex of phone token. Distinct 256-bit random tokens. Same phone routing token may be used by paired phones; inner device credentials independently revoke access.
- One helper connection per room, up to 8 phones. Reject duplicate helper, do not evict it. Phone with no helper is rejected/offline.
- Phone sends/receives binary TLS byte chunks (at most 65536 bytes). Relay sends helper binary envelope: first byte 1=connect,2=disconnect,3=data; next 16 bytes UUID channel ID; remaining bytes=data for type3. Helper sends type3 data or type2 disconnect envelopes. Relay assigns channel IDs; phone cannot choose or inject a different ID.
- Channels are byte streams; chunk boundaries have no TLS/application significance. Bounded queues; slow peer disconnects, never drops bytes silently. No payload logs or disk spool.
- GET `/healthz` constant health JSON, no room identifiers.

## Inner TLS
- Windows Rustls server with generated self-signed P-256 certificate for `pocket.local`, TLS1.2/1.3.
- Android SSLEngine client pins SHA256 of exact certificate DER supplied in QR, checks certificate validity; use peer name pocket.local. No permissive TrustManager, no plaintext fallback.
- After TLS handshake: each JSON message has a 4-byte unsigned big-endian length prefix then UTF-8 bytes (max 16MiB).
- Requests `{id: string, method: string, params: object}`; replies `{id, result}` or `{id,error:{code:string,message:string}}`; notifications `{method,params}`.
- JSON messages serialized, no batching. Unique command ID for mutating operations. Unknown outcomes never automatically replay.

### Negotiated large replies

Clients advertise `transport.chunkedReplies.v1` in `hello.params.capabilities`;
the helper advertises it in the hello result. Replies larger than 16 KiB may
then arrive as `pocket/replyChunk` notifications. `params` contains `replyId`,
zero-based `sequence`, `totalBytes`, and base64 `data`. Each decoded block is
16 KiB except the final block. Notifications and replies for other requests can
arrive between blocks. A cancelled request's remaining blocks are discarded.

When both peers also advertise `transport.zlibReplies.v1`, the helper may
compress a reply's UTF-8 JSON with one zlib stream. Each compressed chunk also
contains `encoding: "zlib"` and `decodedBytes`. `totalBytes` is the compressed
stream length; `decodedBytes` is the exact original JSON byte length. All chunks
of one reply carry the same metadata. Compression is attempted above 64 KiB
and used only when it saves at least one eighth of the original bytes. Small or
incompressible replies retain the ordinary encoding; events are not compressed.

The original JSON and transmitted stream each remain bounded to 16 MiB. Queue
reservations count the larger length, with a 32 MiB total budget. The receiver
inflates incrementally, validates UTF-8, checks the exact decoded length and
zlib checksum, and rejects trailing streams, dictionary requirements, changed
metadata or mismatched reply IDs. It does not allocate a second complete JSON
string. Compression changes transport bytes only: fields and history content
are restored before the application receives the reply. Peers without the new
capability retain their existing wire format and limits.

## Pairing QR
`{"v":1,"relayUrl":"wss://.../pocket","room":"...","phoneToken":"...","certificateSha256":"hex","pairingToken":"...","expiresAt":unixSeconds,"computerName":"..."}`
Base relay URL includes any Caddy path prefix. One-time pairingToken expires after 5 minutes, consumed atomically by Windows. QR bearer only confers pairing during that window; never log payload.
After TLS: `pair {pairingToken,deviceId,deviceName}` returns `{deviceId,deviceSecret,computerId,computerName}`. Device secret 256-bit random, stored hashed on Windows; Android stores under Keystore encryption.
Reconnect: `hello {protocol:1,deviceId,deviceSecret}` returns `{protocol:1,computerId,computerName,capabilities:[...],runtimes:[...]}`. Every other method requires hello. Revoked devices rejected and active connection closed.

## Application methods
- `runtimes/list {}` -> `{data:[{id,source:"desktop"|"cli",version,configStoreId,online,loadedThreadIds:[]}]}`.
- `threads/list {cursor?:object,limit?:int,search?:string,archived?:bool}` -> `{data:[{id,runtimeId,source,name,preview,cwd,updatedAt,status,conflict}],nextCursor:object|null}`. id is the native thread ID. Deduplicate by computer/config store/native ID. Cache friendly; offline histories remain displayable.
- `codex/request {runtimeId,method,params,commandId?:string}` -> native RPC result, with a Pocket snapshot watermark where applicable. Mutating methods require commandId. Supported native surface: thread/start, thread/read, thread/resume (helper validates ownership before native resume), thread/list, thread/loaded/list, thread/name/set, thread/archive, thread/unarchive, thread/turns/list, thread/items/list, thread/queue/list, model/list, turn/start, turn/steer, turn/interrupt. Capability negotiation may restrict per runtime. Queue pages come from the native queue; they are not inferred from mobile drafts. Do NOT offer configuration/auth write methods, arbitrary command/exec, or delete.
- `approvals/respond {runtimeId,requestId,response,commandId}` -> `{status:"submitted"|"accepted"|"unknown"}`. Request ID is opaque JSON, including bridge generation token. Scope to original runtime and pending request. Native resolution invalidates all other views.
- `commands/status {commandId}` -> `{status:"submitted"|"accepted"|"unknown"|"rejected",result?:any}` or not_found.
- `sync {cursors:{runtimeId:{epoch,sequence}}}` -> `{events:[{runtimeId,cursor,event}],snapshotRequired:[runtimeId]}`. New connection with no cursor gets snapshotRequired for current runtimes.
- `devices/list {}` -> `{data:[{id,name,createdAt}]}`; `devices/revoke {deviceId,commandId}`.
- `attachment/upload {name,mime,base64,commandId}` -> `{attachmentId}`. Max 8MiB decoded; JPEG/PNG/WebP only, inspect file signature. Native input `{"type":"pocketImage","attachmentId":"..."}` is replaced on Windows with native localImage using server-created path. Never accept arbitrary phone-provided file paths. Attachments scoped to paired device, time bounded.

## Notifications
- `codex/event {runtimeId,cursor:{epoch,sequence},event:<unchanged native RPC notification/server request>}`.
- `runtimes/changed {data:[Runtime]}`.
- `connection/state {state:"online"|"offline"|"reconnecting",message?:string}` is local mobile UI state, not native data.

Native approval methods: item/commandExecution/requestApproval, item/fileChange/requestApproval, item/tool/requestUserInput. Render unknown native requests as desktop-required; never default accept. Requests with command/file decisions use native schemas; user-input answers preserve question IDs. Native `serverRequest/resolved` or bridge `pocket/approvalResolved` closes them. Closing an obsolete card does not imply the phone's response was accepted. CLI transport may rely on the native daemon's multi-client arbitration.

Native timeline: thread/read includeTurns for initial supported versions; paginate with native turn/item APIs when exposed. Persist native turn/item IDs; append agentMessage/delta, commandExecution/outputDelta, finalized item/completed replaces accumulated partial. Do not force scroll if user scrolled upward. Thread drafts/pins/UI expansion/scroll are local, keyed by computer+configStore+native thread.

## Ownership and approval recovery

Version 0.5.1 adds `thread/context/read {runtimeId,threadId}` with numeric-only `{status,source,updatedAt,turnId,usage}`. The helper may recover the most recent token counters from a bounded tail of an exact-ID native history file inside the verified configuration store. Callers cannot supply paths. Missing history data does not erase a valid cached usage snapshot.

`thread/permissions/read {runtimeId,threadId}` returns `{status,revision,currentPresetId,presets}`. `thread/permissions/update {runtimeId,threadId,presetId,expectedRevision,commandId}` accepts only a published preset and matching opaque revision. Exact built-in presets and existing named native profiles are translated on the computer; generic native requests still cannot inject permission/configuration overrides. Updates affect subsequent turns of this thread only. Native schema support, ownership, current policy and command ledger checks apply; unknown outcomes are not replayed.

Thread directory rows may include `isSubagent`, `parentThreadId`, and `nativeSource`. These fields classify presentation without replacing native identity. Child readers retain their parent selection and use the shared event journal; closing a reader never unsubscribes or stops a native task globally.

Disconnected engines keep their known ownership claims in durable `ownership.json`. A new helper/runtime cannot take over a live but unreachable owner. On Windows, the authenticated native engine PID and process creation FILETIME establish process identity. Confirmed termination or PID reuse can release its claim; missing descriptors, missing identity, access denial and query failure cannot. Other platforms retain uncertainty. A complete current-generation native inventory can reconcile claims. Failed persistence blocks ownership-dependent dispatch.

Inactive resume and rename/archive/unarchive require an exact-ID native `thread/read`, a fresh ownership check and a one-use bridge proof. Proofs are scoped to the helper connection and cannot authorize permission, sandbox or configuration overrides. Duplicate live owners remain a conflict.

Desktop bridge arbitration records the original request ID, thread ID, winning connection and exact response. A local `pocket/approvalSubmitted` receipt only proves submission. The broker retains the submitted command after closing its card; transport loss or helper restart before confirmed completion leaves it Unknown. The later native `serverRequest/resolved` can also mean cancellation, so it supplies UI-closure evidence only. Current native versions have no positive acknowledgement that an approval response was applied; desktop and CLI outcomes remain Unknown until independently inspected. Winning arbitration prevents a second effective decision but does not itself prove native application. Internal winner, response, process identity and completion fields are not exposed to phones. Generic CLI resolution lacks winner evidence and therefore does not terminally accept a phone decision.

Helpers advertising `approvals.mcpConsent.v1` also hand over `mcpServer/elicitation/request`, the request Codex makes before it runs an MCP server's tool, from runtimes that have no window of their own to ask in (a runtime Pocket manages). It is tokenised and answered through `approvals/respond` like the others. The response is `{"action":"accept","content":{}}`, optionally with `"_meta":{"persist":"session"}` where the request's `_meta.persist` offers `"session"`, or `{"action":"decline"}` / `{"action":"cancel"}`. `accept` is taken only for a confirmation with nothing to fill in (`mode:"form"`, an empty `requestedSchema.properties`, not a sign-in); a request with fields, a page to open or a sign-in can only be declined from a phone. `"persist":"always"` is refused: it changes the computer's configuration. A helper without the capability forwards the request with its native id and cannot take an answer; the phone then says the request must be answered on the computer.

On helper reconnect, authenticated `pocket/approvals/list` recovers still-open shareable requests. The broker assigns fresh opaque mobile tokens; old tokens and stale connection events cannot act on new approvals. Desktop-only tool callbacks remain on the desktop.

## Error and command reconciliation

| Code | Client treatment |
|---|---|
| `unauthorized`, `revoked`, `expired`, `protocol_mismatch` | Authentication/pairing/protocol refusal; reconnect or pair as appropriate. |
| `unsupported`, `invalid_params`, `busy`, `rejected` | Definite refusal before dispatch or explicit native rejection. Show the fixed safe message. |
| `agent_not_installed`, `agent_adapter_missing`, `agent_start_failed` | `runtime/ensure` with `agent` started nothing; see Other agents. |
| `agent_auth_required`, `agent_start_failed` from `codex/request` | The agent's Host is running, but nobody is signed in to the agent on the computer, or the agent's own program could not be run or stopped. Nothing was begun. |
| `unknown` | Dispatch/completion is uncertain. Preserve the journal and draft; never replay automatically. |
| `not_found` from commands/status | No retained record. This is not evidence that a previous command never ran. |

Unknown native errors remain conservative. Diagnostics and prior rejected-result text are redacted from public errors. Duplicate accepted command IDs return the persisted result; submitted/unknown IDs cannot execute again. New-thread operations without a native ID also have a local journal entry and a global recovery notice. Manual reconciliation binds the inspected command set and chat generation, refreshes authoritative native history/directory/devices as applicable, and records inspection without replaying the original action.

While any `unknown` command remains in the journal (`uncertainSend`), mutating chat actions stay disabled with the reason "先确认上一条消息的发送结果" until the user runs 核对原生历史.

## Persisted history and explicit takeover (2026-11-17)

Windows helpers that advertise `runtime.ensure.cli` support `runtime/ensure` with `source: cli` to prepare the configured default profile for a new CLI chat. The broker reuses a verified shared daemon or asks the native CLI to start it; this never resumes a thread. `starting_cli` means startup was accepted, not that a runtime is ready. The client polls `runtimes/list` for a ready runtime in the returned `configStoreId` (and the returned `runtimeId` when present) before creating the chat. Existing `source: desktop` requests are unchanged.

`threads/list` also includes configured profiles whose native runtime is offline. Rows are deduplicated by computer/configuration store/native thread ID and may use `runtimeId = history:<configStoreId>`. The extra fields `readable`, `controllable`, `controlReason`, `nativeSource`, and `ownerRuntimeId` are additive. A history alias is a read route, never permission to send. Existing ownership/conflict checks still govern all writes. Private assistant threads are excluded.

`threads/history/read` is a read operation. Parameters are `configStoreId`, `threadId`, optional `computerId`, `cursor`, and `limit` (1–100, default 20). It returns `thread`, a chronological `data` page of turns, `nextCursor`, `historyState`, `readOnly: true`, and `readSource: persisted`. Cursors are opaque and bound to profile/thread. Empty history is distinguished from missing or unknown storage via `historyState` or `native_history_unavailable`; opening this route never starts/resumes native execution. Images are projected to existing authenticated `thread/media/read` references with the persisted history alias.

Helpers advertising `threads/settings/read` can display a history conversation's saved model and permissions before it is opened in the desktop. Parameters are `configStoreId`, `threadId`, and optional `computerId`. Replies include all three identity fields, `readSource: persisted`, `known: false`, empty `settings`, `savedKnown`, `savedSettings`, and `savedPermissions`. Saved permission status is `saved` or `unknown`; its revision is null and its presets are disabled. Clients validate the complete reply identity and retain any newer local selection. These values describe saved native configuration; current settings freshness, execution ownership, and permission changes still require their existing live checks.

`threads/catalog/read`, separately advertised, reads that configuration store's native model or collaboration-mode catalog without loading the conversation. Parameters are `configStoreId`, `threadId`, optional `computerId`, `method` (`model/list` or `collaborationMode/list`), and native `params`. Replies retain native `data` and `nextCursor` and add `computerId`, `configStoreId`, and `threadId` for validation. The helper uses a matching live profile reader or a supported catalog-only native reader. Opening either metadata route does not attach a desktop follower, resume a thread, or transfer control. Clients without these capabilities retain the existing history/control routes.

`threads/control/read` locates the existing execution owner without starting or resuming a thread. Parameters are `configStoreId`, `threadId`, and optional `computerId`. It returns `runtimeId` and a fresh `runtimes` inventory, or a null ID with `reason`. On supported Windows desktop builds the helper verifies the registered package's named-pipe peer, original thread, loaded state and profile before attaching a `desktopFollower` runtime. Clients retain the same ThreadKey, drafts and paginated history; permissions and writes use the returned runtime. A cached desktop owner whose native thread is not loaded does not grant control. Forwarding timeout/disconnection remains an unknown mutation outcome and must not be replayed.

Desktop follower snapshots publish `thread/settings/updated` only when the canonical settings change. Unchanged approval polls must not trigger permission reloads. Valid `latestTokenUsageInfo` is exposed through `thread/context/read` and the existing `thread/tokenUsage/updated` event; `last` describes the latest model request, `total` contains cumulative usage, and `modelContextWindow` is the reported capacity. Missing or invalid counters do not replace an existing verified snapshot. Background permission reads retain the confirmed mobile display while the next authoritative readback is pending.

`threads/takeover` is a durable mutation, requiring the existing command ID/reconciliation rules. Parameters identify the same `configStoreId`, `threadId`, and optional `computerId`. `phase: ready` returns the verified `runtimeId` and `canSend: true`; `waiting_release` or `waiting_idle` returns a reason and `canSend: false`. Clients preserve the draft and do not resend a turn on these waiting responses. External process release, native capability, ownership, idle state, and connection generation are checked before resuming. Uncertain post-dispatch failures use the existing unknown-operation handling.

`assistant/artifact/read` is a read operation on an existing assistant actor. Parameters are `artifactId` and optional byte `offset`. Replies bind `artifactId`, immutable `version`, `sha256`, `mimeType`, `name`, `sizeBytes`, `offset`, base64 `data`, and `eof`; a chunk is at most 192 KiB. Clients validate identity, version, ordered offsets, total size and final SHA256 and discard a download after computer/connection changes. The route does not grant filesystem paths or execution authority.

## Presence and giving a conversation back (2026-12-12)

`push/presence {foreground, threadId?}` says which conversation's page is open on the phone; `threadId` is absent while the list or any other page is in front. It still decides whether a finished turn is worth a notification, and now also whether the helper keeps a conversation subscribed on the shared CLI daemon: one no phone has reported for 12 seconds, that is idle and has nothing pending and no terminal left running, is unsubscribed so that Codex can unload it and another application on the computer can open it. Nothing is announced to the phone: the next read or write of the conversation subscribes again, or recovers it if Codex has unloaded it meanwhile. Presence lasts 45 seconds and is sent every 15, at once when a conversation's page opens or closes, and when the application changes between foreground and background.

A usage request id (`request_id` in a page of requests and in its cursor) may be up to 1024 bytes; it was 256, which the names CC Switch gives proxied requests can exceed.

## Searching what was said (2026-12-19)

Helpers advertising `threads.search.v1` answer `threads/search {query:string, limit?:int, cursor?:object,
archived?:bool}` -> `{data:[{id, configStoreId, runtimeId, source, name, cwd, updatedAt, archived, hits:[{role,
snippet, start, end, turnId?, itemId?, at?}], hitCount}], errors:[{configStoreId, code}], nextCursor:object|null,
truncated:bool, superseded?:true}`. It is a read: no ledger command, and no conversation is loaded or resumed for it.
`query` is trimmed and must then hold 2 to 200 characters; no other field is accepted (`invalid_params`). ASCII
letters match whatever their case, everything else as written. Only the text of user and assistant messages is
read: not tool output, reasoning, pictures or the context a runtime generates. `limit` (1 to 100, default 30) counts
conversations of one configuration store; `archived` (default false) chooses the list searched, as in `threads/list`.

Rows are conversations with a match, most recently updated first, identified as `threads/list` identifies them
(`runtimeId` may be `history:<configStoreId>`); private assistant threads are left out. `hits` are at most three
matching messages of the conversation, its newest first, and `hitCount` is how many of its messages match. `role` is
`user` or `assistant`. `snippet` is one line of about 120 characters around the first match in the message, white
space runs made one space, `…` where it was cut; `start` and `end` are the match's place in it, counted in Unicode
characters (code points, not UTF-16 units). `turnId` and `itemId` are the ones `threads/history/read` gives the
message, absent where the store does not say; `at` is the message's time in milliseconds, absent when unknown.

The helper reads its own stores (the projected history database, else the conversation's uncompressed rollout) on
a blocking thread for at most 2.5 seconds per request, and at most 16 MiB of one conversation's message text; a
stored message over 1 MiB is not read. A conversation that cannot be read (locked, damaged, missing, compressed
without projected history) is passed over. `truncated: true` says the request stopped before everything was read;
`nextCursor`, opaque and bound to the query, continues where it stopped, which may be inside a conversation: that
conversation can then come again in the next reply with further hits. `nextCursor` without `truncated` is the next
page. A store whose index cannot be read is named in `errors` and the others are still searched. A newer
`threads/search` from the same device ends the older one, whose reply then carries what it had with
`superseded: true`.

## Native answer rendering

Native agent messages may contain `:codex-<name>{key="value" ...}` or `::codex-<name>{...}` directives. The phone strips them outside fenced code. `codex-file-citation` entries become file chips (deduplicated by path); other directive names are dropped from display. Directives inside code fences are shown verbatim.

## Raw reply frames (2026-12-08)

Peers that both advertise `transport.binaryReplies.v1` (beside the chunk and zlib capabilities, which it requires) may
exchange a second kind of frame on the inner stream. A length prefix with its top bit set announces a raw frame; the
remaining 31 bits are its length, at most 32 KiB of payload plus the header. Its body is not JSON:

| Bytes | Meaning |
|---|---|
| 1 | kind; `1` is a block of a reply |
| 1 + n | the reply's request ID, behind one length byte (1–128 bytes of UTF-8) |
| 1 | flags; bit 0: the stream is one zlib stream |
| 4 | sequence, from zero (big-endian u32, as are the next two) |
| 4 | length of the stream these blocks make up |
| 4 | length of the reply's JSON (equal to the stream's length when not compressed) |
| rest | the block: 32 KiB, or what remains |

The receiver applies the checks of `pocket/replyChunk` unchanged (order, constant metadata, exact lengths,
incremental inflation, UTF-8, the reply's own `id`, a reply nobody is waiting for is dropped) and hands the
application the same reply. Only the helper sends raw frames, and only replies: requests, events and errors raised
before a reply exists stay JSON. With this capability a reply longer than 1 KiB is compressed when that saves an
eighth of it, so directory pages and settings travel compressed too, and nothing is base64. A raw frame that was not
negotiated is `invalid_reply` and ends the connection.

Events that are already waiting when the session comes to write one leave in a single write (at most 64 frames or
48 KiB): on the relay path each write is a TLS record and a WebSocket message of its own. Nothing is delayed for
this; framing and order are unchanged, so it needs no capability.

## Running terminals (2026-12-08)

`codex/request` additionally carries two native methods, each only for a runtime whose exported schema has it
(they are experimental in Codex) and only for a thread that runtime has loaded:

- `thread/backgroundTerminals/list {threadId, cursor?, limit?}` is a read. Rows are native's:
  `{itemId, processId, command, cwd, osPid?, cpuPercent?, rssKb?}`. `itemId` is the `commandExecution` item whose
  `item/commandExecution/outputDelta` events carry the terminal's output; `processId` is Codex's name for the
  process, not an OS PID.
- `thread/backgroundTerminals/terminate {threadId, processId, commandId}` is a mutation under the usual command
  ledger. It is the only thing a phone may do to a process, and it can only name a terminal native listed for that
  thread. `thread/backgroundTerminals/clean`, `process/*`, `command/exec*` and `thread/shellCommand` stay closed.

A desktop runtime answers through the bridge it was started with; a bridge older than this change does not list the
methods, and the phone then falls back to the conversation's own rows (a command with a `processId` that never
completed), which it labels as uncertain and cannot stop.

## Page preview (2026-12-08)

Helpers advertising `preview.v1` let a paired phone look at a page served on the computer's own loopback address.
None of these are ledger commands; all are scoped to the device that opened the preview.

- `preview/open {port}` -> `{previewId, port, title, path}`. Nothing but the port is accepted. The helper refuses
  (`rejected`) its own listeners and a fixed list of ports that belong to shells, remote desktops, mail, file sharing,
  databases, caches, cluster control and debuggers; answers `not_found` when neither `127.0.0.1` nor `::1` accepts a
  connection; and `rejected` again unless `GET /` (following at most three redirects that stay on the port) answers
  with an HTML content type. At most four previews per device; one idle for thirty minutes is dropped.
- `preview/http {previewId, method, path, headers?: [[name, value]], body?: base64}` ->
  `{status, headers, totalBytes, text? | base64?, bodyId?}`. `path` must begin with `/`; the URL built from it is
  parsed again and must still name the preview's loopback address and port. The server is addressed as
  `localhost:<port>` (`Host`, and `Origin`/`Referer` rewritten to match); hop-by-hop, `Accept-Encoding`, `Forwarded`
  and `X-Forwarded-*` headers are not passed. Redirects are returned, never followed; a `Location` on the server's
  own address is made relative. A body that is valid UTF-8 and at most 3 MiB is `text`; otherwise the first 3 MiB
  are `base64` and the rest is read with `preview/body {bodyId, offset}` -> `{base64, offset, eof}` within 90
  seconds. Request bodies are at most 8 MiB, responses 64 MiB. An upstream failure is a `502`/`504` reply, not an
  error; `text/event-stream` is answered `502` (`x-pocket-preview: stream-unsupported`).
- `preview/ws/open {previewId, path, protocols?, headers?}` -> `{socketId, protocol}`;
  `preview/ws/send {socketId, text | base64}`; `preview/ws/read {socketId, waitMillis}` ->
  `{messages: [{text} | {base64}], closed: {code, reason}? }` returns at once when anything has arrived and otherwise
  waits up to 25 seconds; `preview/ws/close {socketId}`. Closing a socket or its preview makes a waiting read return
  closed immediately. At most eight sockets per preview; a reader that falls 4 MiB behind is closed (1009).
- `preview/close {previewId}`.

Helpers advertising `preview.evaluate.v1` also answer `preview/evaluate {page, goal?, images?, model?, runtimeId?}` ->
`{summary, issues: [{id, category, severity, title, detail, selector, fix?, file?, line?}], model?, effort?, code?}`.
`page` (at most 48 KiB) is the phone's
description of the page in words: address, viewport, a list of elements with selectors and positions, what measuring
found, and what the console reported. `goal` (at most 4 KiB) is what the reader last asked the conversation for.
`images` are at most two attachment ids from `attachment/upload`, owned by the calling device. No other field is
accepted: in particular no directory, sandbox or approval setting. The helper runs one `codex exec --ephemeral
--sandbox read-only` in an empty temporary directory with the profile of `runtimeId` (or the first configured Codex
home), shares the two places of `stash/ai` (`operation_in_progress` when both are taken), and gives up after 150
seconds. The prompt and the reading of the reply belong to the helper: the page's and the goal's words are quoted as
data, the reply must contain one JSON object, `category` is one of `error`, `layout`, `interaction`, `visual` and
`severity` one of `high`, `medium`, `low` (anything else becomes `visual` / `medium`), at most twelve issues are kept
and every string is cut to a fixed length. It is not a ledger command and writes nothing to any conversation.

Helpers advertising `preview.evaluateOptions.v1` also take `effort` (`none`, `minimal`, `low`, `medium`, `high` or
`xhigh`; anything else is `invalid_params`) and pass it to the evaluator as its `model_reasoning_effort`, and their
reply carries `model` and `effort`: the ones asked for, else the profile's own `model` and `model_reasoning_effort`
from its `config.toml`, absent when neither says. A helper without the capability refuses the unknown `effort` field,
so a phone sends it only where the capability is advertised; `model` has been accepted since `preview.evaluate.v1`.

Helpers advertising `preview.evaluateCode.v1` also take `threadId`, the conversation the page was opened from, which
must come with `runtimeId` (`invalid_params` otherwise). The phone never names a directory: the helper reads the
thread from that runtime, and if its `cwd` is a directory that is not the top of a drive, runs the evaluator there
(`--cd <cwd>`, still `--sandbox read-only`, its answer still written to the helper's own temporary directory) with a
prompt that has it find, for each thing it reports, the source that causes it. Each issue then also carries `fix`
(what to change; present, possibly empty, in every reply of such a helper) and, where the evaluator named a file that
exists inside that directory, `file` (the path under it, `/` between its parts) and `line` (1 or more, only with
`file`). A file that does not exist or lies outside the directory is dropped by the helper. The reply to a request
with `threadId` carries `code`: `true` when the evaluator stood in the project, `false` when the thread could not be
read or has no usable directory and the page was looked at by itself. Such a look is given 280 seconds instead of
150. A helper without the capability refuses the unknown `threadId` field.

On the phone a proxy bound only to `127.0.0.1` and `::1` on an ephemeral port serves the WebView through its own
`preview-<UUID>.localhost` hostname. Separate hosts keep cookies separate while preserving HTTP and JavaScript login
within a preview; reopening creates a fresh login session. It turns HTTP and WebSocket traffic into these requests.
It checks both the exact Host and the `User-Agent` secret given to that WebView
alone, and strips it before anything is forwarded. Other origins the page asks for (an API on another port, a CDN)
are the WebView's own business: only the previewed port is tunnelled.

## Other agents (2026-12-20)

Helpers advertising `agents.v1` can host coding agents other than Codex (Claude Code, Gemini CLI, OpenCode, ...). It
is advertised only by an installation that has the adapter (`pocket-acp-adapter`); the Windows package has it.
Each runs behind a Runtime Host in a home of its own, through `pocket-acp-adapter`, which answers the Codex
app-server subset `thread/start`, `thread/read`, `thread/list`, `thread/loaded/list`, `thread/resume`,
`thread/unsubscribe`, `thread/name/set`, `thread/settings/update` (its mode only, see below), `thread/archive`,
`thread/unarchive`, `turn/start`, `turn/interrupt`, `model/list`, `turn/steer`,
`thread/queue/*`, `thread/fork` and `thread/compact/start` (see "What an agent's runtime answers beyond a turn"),
and asks with `item/commandExecution/requestApproval` and `item/fileChange/requestApproval`.

A connection is told of agents only if its own `hello.params.capabilities` contains `"agents.v1"`
(`hello {protocol:1,deviceId,deviceSecret,capabilities:[...,"agents.v1"]}`). To any other connection an agent's
runtime does not exist: it is absent from `hello.runtimes`, `runtimes/list`, `runtimes/changed`, `threads/list`,
`sync` (events, `snapshotRequired`, `cursors`, `pendingRequests`), `diagnostics` and the `runtimes` of
`threads/control/read`; no `codex/event` or `thread/access/changed` of it is sent; every request that names it, and
`agents/list` and `runtime/ensure` with `agent`, is `unsupported`. A push for an agent's conversation goes only to
devices whose last hello declared it. The top-level `hello.capabilities` are those of the Codex runtimes alone.

- `runtimes/list` / `runtimes/changed` rows of an agent's Host carry `agent:"<id>"` and `agentName:"<name>"` (both
  absent for Codex), `source:"cli"`, `role:{kind:"agentHost",agent,name,generation,reconciliationRequired}` and a
  `configStoreId` that is the agent's own. `capabilities` lists what the adapter's schema has plus
  `thread/settings/read`, `thread/media/read`, `thread/context/read` and the workspace reads; it has no permissions,
  edit, extensions or quota entries. `version` is `"unknown"`.
- `agents/list {refresh?:bool}` -> `{data:[{id,name,installed,online,runtimeId:string|null,configStoreId:string|null,
  reason:null|"not_installed"|"adapter_missing"|"start_failed",detail?:string}]}`. Codex is not in it. `installed`:
  the agent's program was found on the computer (no program is run to look; the answer is kept 30 seconds unless
  `refresh` is true). `online`: its Host is attached. `configStoreId` is known once the agent has been started.
  `reason` is null for an online agent and for one that is installed and not started yet. `detail`, only with
  `start_failed`, is where the last start stopped: `installation`, `home`, `host`, `attach` or `registration`.
- `runtime/ensure {source:"cli",agent:"<id>",commandId}` starts that agent's Host, or attaches to the one already
  running in its home, and answers `{phase:"ready",runtimeId,configStoreId,source:"cli",agent:"<id>"}`. It is a
  ledger command like the request without `agent`, which is unchanged. Errors: `agent_not_installed`,
  `agent_adapter_missing` (this installation has no adapter), `agent_start_failed` (see `agents/list`),
  `invalid_params` (an id that is not `[a-z0-9-]{1,32}`, or a `source` other than `cli`).
- `threads/list` rows read from an agent's Host carry `agent:"<id>"`, `source:"cli"`, `preferredMode:"cli"` and the
  Host's `runtimeId`. A Host that does not answer adds `{configStoreId,code:"runtime_unavailable",agent}` to `errors`
  and leaves the rest of the list. An agent's conversations are listed only while its Host is attached.
- With the Host's `runtimeId`: `codex/request` (the native surface above; a method the adapter's schema lacks is
  `unsupported`), `approvals/respond` (`{decision}` as for Codex, within `availableDecisions`),
  `thread/settings/read`, `thread/media/read`, `workspace/*`, `references/list`, `thread/access/read`,
  `thread/access/cancel` and `thread/access/update` with `mode:"cli"` (prepares an unloaded conversation where it
  lives). `thread/context/read` answers what the agent reported while it ran, else `status:"unsupported"`;
  `thread/permissions/read` answers `status:"unsupported"`, `reasonCode:"native_unsupported"`.
- `unsupported` for an agent's `runtimeId` or `configStoreId`: `thread/permissions/update`, `thread/edit/*`,
  `extensions/*`, `quota/*`, `preview/evaluate`, `tasks/summary`, `stash/ai`, every `assistant/*`,
  `thread/access/update` with `mode:"desktop"`, `threads/takeover`, `threads/takeover/status`, `threads/control/read`,
  `threads/history/read`, `threads/settings/read`, `threads/catalog/read`, and any read through `history:<store>`.

### An agent's mode

An agent may have modes of its own that say how far it acts without asking, or that it only plans (Claude Code:
`default` asks before making changes, `acceptEdits`, `plan`, `auto`, `bypassPermissions`). Which one a session opens
in is the agent's own configuration on the computer: with `bypassPermissions` no approval ever reaches a phone.

- A runtime whose agent has modes lists `agentMode` in `capabilityFields["thread/settings/update"]`.
- The `thread` of `thread/start`, `thread/resume`, `thread/read` and each row of the native `thread/list` carries
  `agentModes: {current: string|null, available: [{id, name, description}]}`; the member is absent where the agent
  offers none. For a conversation without a session it is what the agent last offered and the mode the conversation
  was last in. Names and descriptions are the agent's own words.
- `codex/request {runtimeId, commandId, method:"thread/settings/update", params:{threadId, agentMode}}` -> `{}`. It
  is a write to a loaded conversation like `turn/start` (resume an inactive one first). `agentMode` is a string of 1
  to 64 characters and never comes with `serviceTier` (`invalid_params`); a runtime that does not list the field is
  `unsupported`, which is every Codex runtime; a mode the agent does not offer, or will not change to, is the
  native error. The mode is kept with the conversation: a later session of it is put back in it.
- `codex/event` with `{method:"thread/agentMode/updated", params:{threadId, agentModes}}` follows every change,
  whoever made it (the agent leaves its plan mode by itself), and a change of the modes offered.
- `collaborationMode.mode:"plan"` on `turn/start` puts the session in the agent's `plan` mode, and the next turn
  without it puts the session back in the mode it was taken out of. A mode chosen with `agentMode` is left alone.

A person's own agents are a list in `agents.json` in the helper's state directory:
`[{"id","name"?,"command","args"?,"env"?}]`, `command` an absolute path or a program name. An entry with the id
of a built-in agent replaces how that agent is started; an invalid entry is left out. A phone cannot write it.

### What an agent's runtime answers beyond a turn

The adapter also answers these requests of Codex's, with Codex's shapes, so a phone asks them as it asks Codex
(`codex/request`; each is in the runtime's `capabilities` only where the adapter's schema lists it):

- `thread/queue/list|add|update|delete|reorder|start` and the event `thread/queue/changed {threadId}`. A message
  added while a turn runs waits; it is sent as a turn of its own when that turn ends with `completed`. After a turn
  that failed or was stopped what waits stays, until `thread/queue/start {threadId, queuedSubmissionId?}` or until a
  later turn ends well. Added with nothing running, it is sent at once. The queue is kept across restarts.
- `turn/steer {threadId, input, expectedTurnId?, clientUserMessageId}` -> `{turnId}` (the running turn). The Agent
  Client Protocol has no way to speak into a running turn: the turn is cancelled (`interrupted`) and the message is
  the next turn, ahead of everything that waits, to a session that still holds all the stopped turn did. With no
  turn running, or another than `expectedTurnId`, it is an error and nothing is sent.
- `thread/fork {threadId, attachToSource?, beforeTurnId?, excludeTurns?}` -> as `thread/start`; the new `thread`
  carries `forkedFromId`. The fork has the turns of its source (those before `beforeTurnId`, where given). An agent
  that can fork a session (`sessionCapabilities.fork`) gives the fork its own fork of it; for any other agent, and
  for a fork from an earlier turn, the fork's first prompt is led by a digest of what was said (below).
- `thread/compact/start {threadId}` -> `{}`. An agent that lists a command named `compact`, `compress` or
  `summarize` is asked to run it, in a turn whose one item of its own is `contextCompaction`; `thread/compacted
  {threadId, turnId}` follows its `turn/completed`. For an agent with no such command the session is replaced by a
  new one, whose first prompt is led by the digest; the same turn and event are said at once.
- The `thread` of `thread/start`, `thread/resume` and `thread/read` carries `agentCommands: [{name, description,
  hint: string|null}]` while a session of it is open and its agent lists any (ACP `available_commands_update`), and
  `codex/event` with `{method:"thread/agentCommands/updated", params:{threadId, agentCommands}}` follows every
  change. They are what the agent takes after a slash; a phone writes `/name` into the message, nothing else.

A session that was not there for what was said (a fork, a session the agent lost, a compaction by replacement) is
told of it once: the prompt of its next turn begins with one text block, `<pocket-context kind="history">` ...
`</pocket-context>`, holding the first request and as many of the latest turns as fit in 24,000 bytes (what was
asked, the answer each ended on, the commands run and the files changed). It is not part of the `userMessage` item:
the reader's message stays what the reader sent.

### Stopping an agent's Host

Helpers advertising `agents/stop` answer `agents/stop {agent}` -> `{stopped:true}`: the agent's Host, and the agent
with it, ends, if nothing runs in it. Its conversations stay and it is started again by the next `runtime/ensure`
with `agent`. One that is not running is `{stopped:true}` already. Errors: `agent_busy` (a turn, a request or an
unconfirmed write is under way; the Host keeps running), `invalid_params`, `unsupported` for a connection that did
not declare `agents.v1`.

### Searching an agent's conversations

Helpers advertising `threads.search.agents` also read, for a connection that declared `agents.v1`, the
conversations of other agents from their adapters' own journals, running or not. Such a row of `threads/search`
carries `agent:"<id>"`, `source:"cli"`, the agent's `configStoreId`, and as `runtimeId` the agent's Host where it is
attached, else `history:<configStoreId>` (start the agent with `runtime/ensure` to open it). What Pocket put ahead
of a message (`<pocket-context>`) is not searched.

## Conversations that work together (2026-12-20)

Helpers advertising `collab.v1` link conversations, of Codex and of other agents alike, for connections that
declared `agents.v1` (`unsupported` for any other).

- `collab/start {runtimeId, threadId, agent, kind, note?}` -> `{link}`. `kind:"handoff"` hands the conversation to
  `agent` (`"codex"` or an agent's id) to go on with; `kind:"delegate"` gives `agent` a task from it, and then
  `note` (the task, at most 16,000 bytes) is required. The helper reads the conversation, begins a new one in the
  same folder on the agent's runtime (starting the agent if need be; for Codex, the conversation's own runtime where
  it is Codex's, else the one Pocket's sessions run in), names it, and sends its first message, all as the asking
  device would through `codex/request`. The source is only read. The reply comes when the far end has been begun or
  could not be: the link then says `status:"failed"` with `error`, a refusal's code (`agent_not_installed`,
  `agent_auth_required`, `agent_start_failed`, `runtime_offline`, `rejected` for a hand-over from a conversation in
  which nothing was said, ...). Allow more than the usual time for the reply.
- The first message of the far end is `<pocket-context kind="handoff"|"task" from="<name>" agent="<id>"
  title="<source title>">` ... `</pocket-context>`, a blank line, then `note` (for a hand-over without one:
  `Carry on from where this left off.`). The context says where the conversation comes from and, unless an agent
  gave the task itself, carries the digest of the source (24,000 bytes for a hand-over, 8,000 for a task). It is
  part of the message as sent; a client shows it as where the conversation comes from, not as the reader's words.
- `collab/list {}` -> `{data:[link]}`, oldest first, at most 400. `link`: `{id, kind, by:"user"|"agent", from, to,
  note, status, turn:string|null, result:string|null, error:string|null, createdAt, updatedAt}` with `from` and
  `to` as `{store, thread, agent, name, title}` (`to.thread` is empty until the far end is begun). `status` is how
  the far end stands: `starting`, `running`, `waiting` (it asked for an approval or an answer), `completed`,
  `failed`, `interrupted`; it follows every later turn of that conversation too. `result` is the last assistant
  message of the turn `turn`, at most 8,000 bytes.
- The notification `collab/changed {link}` follows every change of a link's `status` or `turn`. What the far end
  says on the way is not announced.

An agent gives tasks by itself through the MCP server `pocket` that the adapter gives every session it opens
(`agent.json`: `collab:{command,args}`, written by the helper; the server is `pocket-agent collab-mcp --state <dir>
--agent <id> --thread <id>`, speaking MCP on its standard streams and asking the running helper over its local
control channel). Its tools are `list_agents`, `delegate_task {agent, task}`, `wait_tasks {task_ids?,
timeout_seconds?}`, `read_task {task_id}`, `send_to_task {task_id, message}` and `stop_task {task_id}`. A task is a
link with `by:"agent"`, begun for the device that last wrote to the giving conversation; with none, or for a
conversation that is itself doing a task, or with six tasks under way, it is refused. Whether the agent may call the
tool at all is its own mode's to say: where it asks, the approval reaches the phone like any other.

## A conversation with a team in it (2026-12-21)

Helpers advertising `team.v1` keep teams in conversations, for connections that declared `agents.v1` (`unsupported`
for any other). The conversation is an ordinary one and its agent leads: what is sent to it with `turn/start` goes
to it as before. A member is a role, `{name, agent, model?, brief}`: `name` is what stands after an `@` (at most 24
characters, no white space, none of ``@`"'<>,，、：:;；()（）[]``, not `lead` or `user`, unique in the team without
regard to case), `agent` is `"codex"` or an agent's id, `brief` is its part in the reader's words (at most 2,000
bytes). Each member has a conversation of its own in the lead's folder, begun the first time it is addressed.

- `team/list {}` -> `{rooms:[room], templates:[template], modelSelection?:true}`. `modelSelection` is present when the
  helper accepts the management window's model catalog calls. The optional field keeps older helpers readable.
  `room`: `{id, lead:{store, thread, agent, name}, cwd,
  title, members:[member], notice:string|null, createdAt, updatedAt}`; `member`: the role with `agentName, store,
  thread` (both empty until it is first addressed), `status` (`idle`, `starting`, `running`, `waiting` for an
  approval or an answer, `failed`), `turn:string|null`, `error:string|null` (a refusal's code, or `turn_failed`) and
  `waiting`, the number of things asked of it that wait for it to be free (at most four). `notice` is `chain_limit`
  after members were not started because work had been passed on far enough. `model` is the saved model pin, or is
  absent when the member follows the conversation's settings.
- `team/models {agent}` -> `{agent, data:[{model, displayName, isDefault}]}` lists that agent's available models for
  seating a new member. `team/models {roomId, member, agent}` lists the catalog for an existing member. The helper
  checks the room, member name and current Agent, hides catalog entries marked `hidden`, removes duplicates, and
  paginates without starting a conversation or spending a turn. A phone may use the first form only before seating;
  the management window may use the second form only for a member in a local room. A stale model remains visible to
  the reader until it is replaced, and is rejected by the adapter rather than silently changed to a default.
- `team/save {runtimeId, threadId, members:[role]}` -> `{room}`: the team of that conversation as it is to be from
  now on, at most eight members. A member of the same name played by the same agent keeps its conversation. With no
  members the room is removed (`{room:{id, lead, removed:true}}`) and its members' conversations stay as ordinary
  ones. A member's own conversation cannot have a team (`rejected`).
- A member's `model` is applied to `thread/start` when its conversation is first created and to each later
  `turn/start`. Removing the field makes later turns follow the conversation's own setting; changing a saved role
  takes effect on the next member turn and does not alter the lead.
- `team/send {runtimeId, threadId, text, commandId?}` -> `{room, dispatch, members:[name]}`: what the reader says to
  the members it addresses. A member is addressed by `@name` anywhere in `text` outside code (fenced or inline),
  where the `@` does not follow a letter, a digit or one of `._-/\`; the longest name that fits is the one meant, and
  a name ending in a letter or digit must not run on into another. Addressing no member is `invalid_params`: such a
  message is the lead's and is sent with `turn/start`. Each member addressed is started in turn (its conversation
  begun and named `<title> · <name>` if it has none), or, where it is at work, given the message when its turn
  ends. The same `commandId` asked again is answered as it was. Allow more than the usual time for the reply.
  Where a member addressed is at work with four things already waiting for it, the whole message is refused with
  `team_queue_full` before anything is kept or started, for none of the members it addresses.
- What a member is started with is `<pocket-context kind="team" dispatch="<id>" by="user"|"lead"|"<member>"
  member="<name>" from="…" agent="…" title="<room title>">` … `</pocket-context>`, a blank line, then what is asked:
  the reader's message as written, or `「<name>」 asks you:` (`The lead (<agent>) asks you:`) and the paragraph that
  addressed it. The context says who the member is, its part, who the others are, how to address another, and what
  was said in the conversation since its last turn (by the reader, the lead and the other members; at most 8,000
  bytes, the newest kept). `dispatch` is one id for all the members one message addressed, so that a client shows
  the reader's words once. A turn of the lead is led by `<pocket-context kind="team" by="user" member="">` when there
  is something to tell it: who the members are (once, and again when they change) and what they said since its last
  turn. A client shows neither as the reader's words.
- A member, or the lead, addresses another member by beginning a line of its final answer with `@name` (after list
  or quote marks); what is asked is that paragraph. The member is then started for the device that last spoke in
  the room. From one thing the reader said, work is passed on at most two steps deep and ten members are started in
  all; past that nothing is started and `notice` says `chain_limit` until the reader speaks again.
- `team/stop {roomId, member?}` -> `{room}` interrupts the turn of that member, or of every member, and forgets what
  waited for them. A member still `starting` is `idle` at once: the start under way begins no conversation or turn
  after that, and a turn it had already asked for is interrupted as soon as it is there. It is no failure.
- `team/template/save {id?, name, cwd?, roles:[role]}` -> `{template, templates}` and `team/template/delete {id}` ->
  `{templates}` keep teams to be used again (at most 40), for any project or for the one at `cwd`.
- Notifications: `team/changed {room}` whenever a member's `status`, `turn` or `waiting` changes, a member answers,
  or the team itself changes (`{room:{id, lead, removed:true}}` when it is removed); `team/templates/changed
  {templates}`.

A helper that also advertises `team.v2` keeps how far a team works by itself, what it did not start and what each
member is at. Everything above stays as it is, and what follows is nothing an older client has to read.

- `room` gains `rules: {delegate, relay, conclude, depth}` (`true, true, true, 2` by default, and for a room kept
  before) and `held: [{id, by, to, text, reason, at}]`. `delegate`: the lead may start members by itself, with the
  lines of its final answer that begin with `@name`; `relay`: a member may start another the same way; `depth` (1
  to 3): how many steps deep work is passed on from one thing the reader said, ten starts in all as before;
  `conclude`: see below. An ask that a rule or the bound kept from being started is held: `by` is `lead` or a
  member's name, `to` a member's name, `text` what was asked (at most 400 characters), `reason` one of
  `delegate_off`, `relay_off`, `chain_limit` (with which `notice` is `chain_limit` as before), `queue_full` (the
  member already had four things waiting for it; an older client shows it as not started) and `start_failed` (the
  member could not be started, or the helper restarted while it was at work or had asks waiting), `at` milliseconds.
  At most eight are kept, the oldest going first, and one whose member leaves the room goes with it. All are
  forgotten where `notice` is: when the reader next speaks in the room (`team/send`, or a turn of the lead begun by
  a phone).
- `member` gains `asked: {id, by, text, at, intent, chain}|null`, what it was last started with (`id` the dispatch,
  `by` `user`, `lead` or a member's name, `text` the words asked without Pocket's context, at most 280 characters,
  `intent` `"review"` or null, `chain` the chain's id); `said: {text, at}|null`, its last final answer (at most 400
  characters); `queued: [{id, by, text}]`, what waits for it (`text` at most 200 characters; `waiting` is still
  their number); `startedAt`, when what it is doing now began (null while it is idle or failed); and `turns`, how
  many turns of it have ended, however they ended. A text that was cut ends in `…`. Every `at` here and
  `startedAt` are in milliseconds, for a clock that counts up from them (a room's `createdAt` and `updatedAt` are in
  seconds, as before).
- `team/save` takes `rules`: any of the four. One left out stays as it is, and so do all of them when `rules` is
  left out. An unknown key, a switch that is no boolean or a `depth` outside 1 to 3 is `invalid_params`.
- `team/send` takes `to: [name]` (at most eight, each a member of the room whatever its case, else
  `invalid_params`): members addressed besides those `text` names with an `@`, and after them in `members`. With
  `to` the text need address no one. `intent: "review"` (there is no other) with `of: [name|"lead"]` (whose work it
  is; everyone's where no one is named; `of` without the intent is `invalid_params`) has the members addressed told,
  inside the context and never in the words after it, that they review: whose work, to look at what changed in the
  folder (`git status`, `git diff`) and at what was said, to change no file, to write each finding as one line of
  its own, the most serious first, as `::code-comment{title="…" body="…" file="relative/path" start=12 end=14
  priority=1}` (`priority` 0 must fix to 3 nice to have; `start` and `end` may be left out; a double quote or a
  backslash inside a value has a backslash before it), and to end with a line of its own: `::review{verdict="pass"}`
  when nothing must be fixed, `::review{verdict="changes"}` otherwise.
- What a member is started with carries, after `title`, `chain="<id>" depth="<n>"` (0 for what the reader said,
  one more for each step it was passed on) and, for a review, `intent="review"` and `of="前端,lead"` (left out when
  it is everyone's work).
- `team/retry {roomId, member}` -> `{room}`: the member is started again with what it was last asked (`asked`), by
  whom it was asked, under a new dispatch id and in a new chain. `rejected` while it is at work or when it was
  never asked.
- `team/unqueue {roomId, member, id?}` -> `{room}`: forgets one thing that waits for the member (`id` as in
  `queued`; one that is no longer there changes nothing), or all of it.
- `team/reset {roomId, member}` -> `{room}`: the member begins a new conversation the next time it is asked, and is
  told all that was said: `store` and `thread` are empty, `status` is `idle`, `turns` 0, `error` and `said` null;
  `asked` stays, so that it can be asked the same again. `rejected` while it is at work. The conversation it had is
  archived where a runtime that holds it is running; that failing is no error.
- `team/held {roomId, id?, start}` -> `{room}`: with `start: true` the held ask, or all of them, is started as if
  the reader had allowed it: by whom it was asked and in a new chain, one for all the asks one answer made
  (`not_found` for an `id` that is not held). With `start: false` it is forgotten. `notice` goes when nothing is
  held any more.
- The lead concludes (`rules.conclude`). When the lead started members by itself (or the reader started for it what
  was held, or had a member do again what the lead had asked), at least one of them has answered, and nothing of
  that chain is at work, waiting or on its way to a member any more, the helper begins a turn of the lead for the
  device that last spoke in the room. Its input is one text item, `<pocket-context kind="team" by="team" member=""
  intent="conclude" chain="<id>" from="Pocket" agent="pocket" title="<room title>">` … `</pocket-context>` with
  nothing after it: what was said since the lead's last turn, which members ended without an answer, and a request
  to check what they did and tell the user what came of it, or to ask a member again. The turn counts as one of
  the chain's ten starts, and whom the lead addresses in its answer is asked in the same chain. No such turn is
  begun for work the reader asked of members directly; for a chain in which the reader stopped a member, took
  something out of what waited or interrupted a turn; while the lead is at work (it is told ahead of its next turn,
  as before); when the chain is used up (`notice` says `chain_limit`); or when the device is gone. A client shows it
  as it shows what is put ahead of any turn of the lead, never as the reader's words.
- `team/changed {room}` is also sent whenever `rules`, `held`, `asked`, `said`, `queued`, `startedAt` or `turns`
  change.

A client reads a member's turns from the member's own conversation (`thread/read`, and its events like any other
conversation's) and sets them among the lead's by when each began; approvals a member asks for carry the member's
`threadId` and are answered like any other. The computer's own management window reads `team/list`, stops members,
rewrites a room's roles and its rules (`team/members {roomId, members, rules?}`), forgets what waits for a member
(`team/unqueue`) or was not started (`team/held` with `start: false`) and keeps templates over the helper's local
control channel. It has no way to say anything to a member or to start one: `team/held` with `start: true`,
  `team/send`, `team/save`, `team/retry` and `team/reset` are `unsupported` there. It may call `team/models` for a
  seated member and rewrite that member's `model` through `team/members`; the catalog is read from the already
  attached Agent runtime and is not a task or a new Pocket thread.

### Members the lead proposes, and the lead taking a turn after the reader's own asks (team.v3, 2026-12-22)

A helper that also advertises `team.v3` changes three things.

- **The lead concludes what the reader asked too.** A chain the reader began by addressing members directly
  (`team/send`) is concluded like one the lead began, under the same `rules.conclude`. The context opens with "The
  members the user addressed directly have finished." instead of "The members you asked have finished." This
  replaces "No such turn is begun for work the reader asked of members directly" above.
- **A member the reader stopped is told to the lead.** Stopping one member (`team/stop {roomId, member}`) or taking
  what waited for it (`team/unqueue`) no longer drops the chain. The chain is concluded once nothing of it is at work,
  if a member answered or one was stopped. The context names each member stopped while at work, with the first 200
  characters of what it was asked, says that it should look at what they changed so far, names those stopped before
  they began, and says not to ask them again unless the user does. Stopping a member that is still `starting`
  counts as stopping it before it began. In that conclusion turn, an ask of a stopped member is not started. It is
  held with the new reason `stopped`, and `team/held` with `start: true` still starts it. Stopping every member
  (`team/stop` without `member`) still concludes nothing.
- **The lead proposes members.** The lead is told which agents it may propose (`agents/list` ids that are installed
  or running, and Codex). A line of its final answer of its own, outside fenced code, of the form
  `::team-member{name="测试" agent="claude" model="haiku" brief="its part" task="what to ask it first"}` (`model` and
  `task` optional) is a proposal. A name valid as a member's and not seated already, and an agent the helper can run,
  make it one. A proposal of the same name replaces the earlier one, and the room keeps at most four. `room` gains
  `proposed: [{id, name, agent, agentName, model:string|null, brief, task:string|null, at}]`. Proposals go when the
  lead's next turn begins.
  - `team/proposal {roomId, id, accept, role?, task?}` -> `{room}`. With `accept: true` the member is seated as
    proposed, or as `role {name, agent, model?, brief}` where the reader changed it. With `task`, or else the
    proposal's own `task`, it is asked that in the lead's name in a new chain, which the lead concludes. With
    `accept: false` the proposal is forgotten.
  - Errors: `not_found` (no such proposal), `invalid_params`, `rejected` (the team is full or the name is taken).
  - The management window may only turn one down: over the local control channel `team/proposal` is refused unless
    `accept` is `false`.

The answer directive `::team-member{…}` is a proposal and is not shown as text; a client that knows `team.v3` shows
`room.proposed` instead.

## Bringing in an agent's own sessions (2026-12-22)

Helpers advertising `agents.history.import` list the sessions another agent keeps of its own, begun with Pocket or in
the agent's command line, and bring one in as a conversation, for a connection that declared `agents.v1`
(`unsupported` for any other). The agent's adapter must offer listing and loading sessions; one that does not is
`unsupported`.

- `agents/history/list {agent, cwd?, cursor?}` -> `{agent, runtimeId, configStoreId, data:[{sessionId, cwd, title,
  updatedAt:seconds|null, threadId:string|null, team?, member?}], nextCursor:string|null}`. Newest first, as the agent
  pages them. `title` is on one line. `threadId` is the conversation the session already is here. Where that
  conversation is in a team, `team` is the room's title and `member` the member's name (null for the lead's).
- `agents/history/import {agent, sessionId, cwd, title?, updatedAt?}` -> `{agent, runtimeId, configStoreId, threadId,
  imported, thread:{id, name, preview, cwd, updatedAt}}`. The agent replays the session as it loads it, and that
  becomes the conversation's turns, one for each message of the reader's. The conversation goes on in the same
  session, which the agent's command line can also go on in (not both at once). A session brought in already is
  answered with its conversation and `imported: false`. `title`, `sessionId` and `cwd` carry no control characters.
- A `threads/list` row of a conversation brought in this way carries `imported: true`.
- The adapter answers the helper's `thread/import/list {cwd?, cursor?}` and `thread/import {sessionId, cwd, title?,
  updatedAt?}` with the same shapes, from ACP `session/list`, `session/load` and, where offered, `session/close`.
- The management window reads the agents it may look through with `agents/history/agents {}` -> `{data:[…]}` (the
  installed rows of `agents/list`) and calls the two methods above over the local control channel.
