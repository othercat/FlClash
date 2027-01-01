"""Bridge one pinned FlClash HTTPS endpoint to a local MCP stdio client."""

import argparse
import http.client
import ipaddress
import json
import ssl
import sys
from pathlib import Path


def configure(directory):
    endpoint = json.loads((directory / "endpoint.json").read_text(encoding="utf-8"))
    address = ipaddress.IPv4Address(endpoint["address"])
    port = endpoint["port"]
    if not any(
        address in ipaddress.IPv4Network(net)
        for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
    ) or not isinstance(port, int) or not 1024 <= port <= 65535:
        raise ValueError("Expected a private IPv4 endpoint and unprivileged port")
    key = directory / "client.key"
    if key.is_symlink() or (sys.platform != "win32" and key.stat().st_mode & 0o077):
        raise ValueError("Client key must be private")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_verify_locations(cafile=str(directory / "server.pem"))
    context.load_cert_chain(directory / "client.pem", key)
    return str(address), port, context


def forward(endpoint, body, protocol):
    address, port, context = endpoint
    connection = http.client.HTTPSConnection(address, port, context=context, timeout=8)
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    if protocol:
        headers["MCP-Protocol-Version"] = protocol
    try:
        connection.request("POST", "/mcp", body, headers)
        response = connection.getresponse()
        if response.status == 202:
            return None
        if response.status != 200 or response.headers.get_content_type() != "application/json":
            raise ValueError("MCP request rejected")
        return json.loads(response.read(262144))
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--identity", type=Path, required=True)
    args = parser.parse_args()
    try:
        endpoint = configure(args.identity)
    except (OSError, ValueError, KeyError, TypeError):
        sys.exit("Invalid FlClash client identity")
    protocol = None
    for line in sys.stdin.buffer:
        request = {}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or len(line) > 16384:
                raise ValueError("Invalid request")
            reply = forward(endpoint, line, protocol)
            if "id" not in request:
                continue
            if not isinstance(reply, dict) or reply.get("id") != request["id"]:
                raise ValueError("Response mismatch")
            if request.get("method") == "initialize" and "result" in reply:
                protocol = reply["result"]["protocolVersion"]
        except (OSError, ValueError, TypeError, KeyError, http.client.HTTPException):
            if isinstance(request, dict) and "id" not in request and request.get("method"):
                continue
            reply = {
                "jsonrpc": "2.0",
                "id": request.get("id") if isinstance(request, dict) else None,
                "error": {"code": -32000, "message": "FlClash MCP unavailable or rejected the request"},
            }
        print(json.dumps(reply, separators=(",", ":")), flush=True)


if __name__ == "__main__":
    main()
