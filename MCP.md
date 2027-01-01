# FlClash macOS diagnostics over MCP

This optional endpoint serves a single paired device on a private IPv4 network.
It is disabled in standard builds. The core, subscription, system proxy, DNS,
VPN, power, application lifecycle and administrator settings have no remote
mutation tools. The only remote state change is a bounded timing capture.

## Pair two machines

1. Build the macOS app with `--dart-define=FLCLASH_MCP_DIR=<relative directory>`.
   This location is relative to the target user's home. Keep it outside
   application data, backups, shared storage and source control. An absent
   define or missing listener file leaves the service inactive.
2. In that directory, set up `listen.json` with an exact private IPv4
   `address`, the authorized client's private IPv4 `peer`, and an integer
   `port` between 1024 and 65535. The addresses must be different.
3. Generate independent TLS identities on the two machines. Protect directories
   with mode 0700 and private keys with 0600. Keep `server.key` and
   `server.pem` on the server, and `client.key` and `client.pem` on the
   client. Use a self-signed PEM certificate for each identity with its TLS
   role and an IP subject alternative name for the server. Exchange only
   public certificates over an authenticated channel. Put the exact paired
   client certificate in the server directory and the paired server
   certificate in the client directory.
4. Start FlClash. The listener uses TLS 1.2 or higher, requires a valid client
   certificate, compares its SHA-256 digest to the enrolled certificate,
   checks the peer IP and Host, and rejects any browser Origin. Do not forward
   the port through a router. Nothing is added to the core controller API.
5. For a native MCP client supporting mutual TLS, use
   `https://<address>:<port>/mcp`. The stateless JSON transport supports
   initialize, ping, tools/list, tools/call and notifications. It has no SSE
   session and no OAuth discovery. Requests are capped at 16 KiB.
6. For a stdio client, keep a private `endpoint.json` containing the server
   `address` and `port` in the client identity directory. Use Python 3.11+
   with the standard library and a stable copy of `tool/flclash_mcp_stdio.py`.

```sh
codex mcp add flclash-m4 -- /absolute/path/to/python -IBSu /absolute/path/to/flclash_mcp_stdio.py --identity /absolute/path/to/client-directory
```

Check the four tools and call `flclash_status` in a fresh client. Verify a
connection without a client certificate fails and that no unrelated MCP approvals changed.
If the address changes, recheck the network, update both endpoints and renew
the certificate for any changed subject alternative name. To revoke access,
stop the app, remove the paired public certificate or disable `listen.json`,
then restart and confirm the old client cannot call the endpoint. Removing a
local MCP registration alone does not disable the listener.

## Diagnostics

| Tool | Input | Effect |
| --- | --- | --- |
| `flclash_status` | None | Core, running state, TUN, proxy preference, log level and capture state |
| `flclash_capture_start` | Optional integer `seconds`, 1–600 | New in-memory sample, default 120 seconds. A duplicate start leaves the existing expiry unchanged |
| `flclash_timings` | Optional integer `limit`, 1–128 | Last matching records in chronological receipt order, default 32 |
| `flclash_capture_stop` | None | Stop the MCP sample while preserving the user's logging preference |

The sample shares the opt-in TCP timing hook. There is no change to the configured
log level. At error level, fast uneventful connections are normally absent.
Only recognized timing fields are retained, including short per-capture
identifiers for correlation. Ordinary log messages, hostnames, subscription
data, node names and account details are excluded. Up to 256 records are kept
in memory, cleared on the next start, application exit, or ten minutes after stop.
For a sleep experiment, allow for sleep time when choosing the capture duration.
A client losing connectivity does not hold a permanent lease.

[Timing field reference](core/TCP_DIAGNOSTICS.md) and
[transport specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports).

## Checks

```sh
flutter test --no-pub test/core/diagnostics_mcp_test.dart test/core/mac_power_test.dart test/widgets/tcp_timing_test.dart
dart analyze lib/core/diagnostics_mcp.dart lib/manager/core_manager.dart test/core/diagnostics_mcp_test.dart
```

### Passive macOS wake diagnostics

With capture enabled, `flclash_timings` includes a separate `wake` array. It
holds up to 64 snapshots, independent of the TCP `limit`. The status field
`wakeRecords` counts those snapshots. The core observes the unscoped IPv4
default for an en-family interface, its administrative flags, address presence
and Darwin media status. It does not change routes or send network probes.
The first observation of the capture is marked `armed`. A system sleep
generates a `sleep` sample. A full wake starts a 15-second observation
window, sampled approximately every 100 ms with changes and periodic
heartbeats retained. A display-only wake does not start a window. Times are
UTC, and `elapsed_ms` refers to the start of that phase in the core. Compare
the timestamp of each event to the app power marker for cross-process timing.
An active link alone does not demonstrate gateway or Internet reachability.

MCP also accepts fast TCP timings for requests started in the wake window
without changing the user's log level. Silent logging remains silent. The
optional `socketKind`, `socketResult`, `sockets`, `socket_start_ms`,
`budget_wait_ms`, `socket_ms`, `after_connect_ms` and `socks_handshake_ms`
fields describe instrumented dials only. The start offset is relative to the
TCP record. The counter includes observed completed attempts. Overlapping
attempts use the first observed successful socket, otherwise the last
observed failure. A queued attempt did not reach the dial callback. The
SOCKS measurement covers the adapter handshake including optional TLS.
The adapter may dial a local helper, whose own sockets are outside this
measurement. Parallel attempts, nested adapters and handshake durations can
overlap. Do not add them to `dial_ms`. Missing fields do not mean zero.
No local or remote socket addresses or interface names are returned.

### Controlling pending connections after a Mac wakes

The first 10 seconds after a full wake allow one recovery event, independent
of MCP capture. An inactive physical default interface must become active on
the same route with UP, RUNNING and IPv4 present. A changed interface, unknown
media or another sleep invalidates the window. No recovery traffic is sent
for a live link at startup or a display-only event.

Only pending native TCP connects on that interface can get a second socket.
It uses the existing resolved public IPv4 endpoint and socket options. The
request, endpoint and wake limits are one, one and eight respectively.
Recently started pending connects take priority. The extra connect has at
most one second within the original deadline. Neither adapter negotiations
nor application writes are replayed. Cellular policy, custom dialers, Fast
Open, multipath and IPv6-preferred requests are excluded.

When present, `redial_start_ms` measures the grant from the TCP record start.
`redial_decision_ms` measures the time from that grant until the race ends.
`redial` is `won` for a selected new socket, `original` for an original winner
or `failed` for no winner. These fields describe socket selection only. End
to end success requires separate TLS and application checks.

### Why a wake redial lost

The optional `fresh_status` classifies the extra connect's own return, even
if it loses. `fresh_stop` records the cancellation signal seen then. For
example, `canceled` with `race_end` and `redial=original` means that selecting
the original connection ended an outstanding redial. A network failure
with `none` is independent of cancellation. A skipped attempt never called
the socket dialer. A connected socket can still lose the race.

`fresh_delay_us` runs from grant to entry into the extra dial. For skipped
attempts it runs to the skip decision. `fresh_elapsed_us` covers that call,
`fresh_budget_us` is its remaining deadline at entry. Compare the sum of
delay and elapsed with `redial_decision_us` measured from the grant. A late
return can be reported after the winner is in use. Only the diagnostic is
deferred, for at most 1250 ms after the TCP record is ready. An unobserved
return has no measured durations. A timeout outcome may arrive just before
the deadline context changes state.

`fresh_peer` and `winner_peer` use the same random per-wake seed for the
resolved IP and port. Compare the labels within that wake only. They are
short and collisions are possible. No raw error, socket address, credentials
or profile data are returned. These fields require wake capture. They do
not increase the connect limits or repeat a network request.

### DNS during a Mac wake

An explicitly armed capture also records DNS metadata for the existing
Apple and Google WWW checks. It never issues a query, flushes caches,
changes macOS logging, or changes proxy choice or redial policy.
The DNS window includes the armed and sleep baseline and 55 seconds after
full wake, bounded by the capture lease. The normal TCP window is unchanged.

* `dns` identifies the probe by a fixed label, or its CNAME chain by an
  alias label. No question names or addresses are returned. Match by id
  throughout one capture, including across sleep and wake. Phase is the
  phase at emission. The same id can begin asleep and finish awake.
  Each row has a UTC start and elapsed microseconds. Use endUtc for the
  actual wall clock of a completion across a sleep boundary.
  Since build 3109, nodeRef identifies a distinct question owner within
  the capture and chainRefs lists up to eight linked CNAME targets in
  traversal order. The core learns up to 32 aliases. captureUs measures
  monotonic time since arming at ingress or completion. Use UTC for wall
  time across suspend.
  An ingress may be followed by an upstream exchange and a TUN UDP or TCP
  write, a local listener reply, or an internal resolution. A successful
  write describes the transport call only. Inspect rcode, address count,
  alias count, TTL, truncation and failure separately. Empty NOERROR with
  aliases does not supply an address. Cache state includes miss, hit,
  stale, or none for a bypass. Signed remainingMs is captured before
  stale TTL rewriting. A shared exchange may only be reported on the
  leading request. The shared marker records delivery of a shared result.
  A refresh can finish after a stale answer was sent. Since build 3108,
  refresh_shared marks shared background work separately with its own
  metadata. Only sent or write_failed describes the transport write.
* Since build 3110, dark_track and dark_join mark a recent alias miss
  and a matching retransmission during the Mac sleep phase. The match
  includes both UDP endpoints, the entire datagram and the resolver.
  None of these keys are exported. dark_merged ends an older copy without
  writing an error. dark_wait means the latest copy is waiting for one
  normal refresh within its own original deadline. dark_done reports
  the result, dark_budget or dark_stop a deadline or power transition.
  Check sent separately. No old address is synthesized or TTL extended.
* retry_wait marks a transient failure while waiting for physical link
  recovery. retry or retry_join identifies the one fresh exchange or a
  waiter. retry_done describes its result. retry_budget, retry_skip and
  retry_limit explain why an attempt could not proceed. sent or write_failed
  is the transport outcome. Upstream errors are categories only.
* `resolvers` summarizes the primary macOS resolver before sleep and
  during recovery. A configured, reachable service does not guarantee a
  reply. `systemDns` summarizes curl A questions from mDNSResponder,
  with microsecond offsets from dnsAnchorUtc. It joins local start and
  result events before discarding identifiers. Empty rdata, CNAME and
  address records are counted separately. The expired flag comes from
  the OS result and cannot establish a system cache hit. The app reads
  the local diagnostic store after 15, 49 and 55 seconds. Missing events
  or unreadable logs are inconclusive. Only the macOS build explicitly
  configured with the paired MCP directory starts these observations.
* Since build 3109, systemDns uses separate OS ordinals. rootRef is
  the curl A question, aliasRefs lists CNAME owners in observed order,
  and answerRef identifies the owner of the returned A or empty record.
  A multipleOwners flag makes an answer ambiguous. These numbers have
  no relation to core nodeRef values. Never compare numbers across reads.
* osDnsEvents covers the sleep marker through the first 55 seconds after
  wake, limited to this capture. The app reads the local store after wake
  and keeps only events linked to the anonymous owners seen by curl.
  nameRef matches those OS ordinals. questionRef groups a daemon question
  for that owner within the read. A send includes its attempt number.
  A receive includes a response code. A negative is a getaddrinfo empty
  result with a reason, potentially from another client for that owner.
  Neither an empty result nor a quiet interval proves a cache hit.
  A renew records an explicit negative TTL change. Like generated and
  suppressed, a nameless signal must match a unique owner on the same
  question within 100 ms and is marked byQuestion. Missing renewals give
  no exact TTL. A sleep-phase event needs independent power evidence for
  DarkWake classification. No query, name token, system identifier or
  client detail leaves the local parser.
* Check osDnsLookbackMs for the requested pre-wake span, osDnsUnlinked
  for unavailable name tokens and osDnsHistoryOmitted for limits of
  2048 parsed history candidates and 144 returned events. A failed long
  read falls back to post-wake results with zero lookback. Use one
  complete read for all system ordinals.
* Inspect dnsRecords, dnsEvicted, per-row drops, osDnsCoveredMs,
  osDnsReadErrors, osDnsOmitted and any tcpOmitted or dnsOmitted.
  The DNS buffer keeps up to 192 rows, discarding routine internal observations first. System
  results are capped at 96 questions. Large replies are shortened for
  the existing stdio transport. Stopping the capture cancels future
  reads and retains sanitized results for the normal retention period.

### Bounded Mac alias recovery

Independent of capture, the Mac core remembers up to 256 recent CNAME
targets per resolver as process-local hashes for five minutes. Only a
single-question TUN A or AAAA miss for such a target qualifies, after a
transient transport error or upstream SERVFAIL. A confirmed physical
inactive-to-active transition on the same interface permits one fresh
exchange per resolver and question, at most four questions per transition.
Duplicate waiters share that result. The retry uses the normal IP resolver
policy, requires 150 ms left, and ends within the original relay deadline
and the first second after link recovery. No new TCP redial slot is added.
Cancellation, explicit negative answers, REFUSED, unknown errors and an
active cellular uplink do not trigger the recovery exchange.
