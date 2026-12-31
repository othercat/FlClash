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
