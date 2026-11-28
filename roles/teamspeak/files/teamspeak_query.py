#!/usr/bin/env python3
"""ServerQuery helper of the noixdev.infra.teamspeak role (standard library only).

Speaks the plaintext query the role publishes on 127.0.0.1 only: the raw query
of TeamSpeak 3 (login serveradmin with the admin password) or the HTTP query of
TeamSpeak 6 (the admin API key in the x-api-key header).

    TEAMSPEAK_QUERY_SECRET=... teamspeak_query.py --edition ts3|ts6 --port PORT COMMAND

The secret (TS3 password, TS6 API key) comes from the environment, never from
the command line. Commands:

    health    one JSON line {"ok": true, "version": ..., "voice_port": ...},
              exit 0; or a one-line reason without the secret, exit 1
    tokenadd  prints a new privilege key of the Server Admin group (the caller
              keeps it out of its output)
    setport   (with --voice-port N) puts virtual server 1 on port N when it
              listens on another one (an imported server); prints one JSON
              line {"port": <the port it had>, "changed": bool}, exit 0. Exit 2
              when the server has no virtual server 1 (the role runs only
              that one), exit 1 for any other failure (no answer yet)
"""

import argparse
import json
import os
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request

HOST = "127.0.0.1"
TIMEOUT = 10

# ServerQuery escaping (both editions use it in the raw protocol).
_ESCAPES = [
    ("\\", "\\\\"),
    ("/", "\\/"),
    (" ", "\\s"),
    ("|", "\\p"),
    ("\a", "\\a"),
    ("\b", "\\b"),
    ("\f", "\\f"),
    ("\n", "\\n"),
    ("\r", "\\r"),
    ("\t", "\\t"),
    ("\v", "\\v"),
]
_UNESCAPES = {code[1]: char for char, code in _ESCAPES}


# The error id both editions answer for a virtual server that does not exist.
INVALID_SERVER_ID = "1024"


class QueryError(Exception):
    """A failure whose message holds no secret; code is the server's error id."""

    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = None if code is None else str(code)


class NoServerOne(Exception):
    """The server has no virtual server 1."""


def escape(value):
    for char, code in _ESCAPES:
        value = value.replace(char, code)
    return value


def unescape(value):
    out = []
    i = 0
    while i < len(value):
        if value[i] == "\\" and i + 1 < len(value):
            out.append(_UNESCAPES.get(value[i + 1], value[i + 1]))
            i += 2
        else:
            out.append(value[i])
            i += 1
    return "".join(out)


def parse_records(line):
    """key=value pairs of a raw query answer; records are split by |."""
    records = []
    for part in line.split("|"):
        record = {}
        for item in part.split(" "):
            if not item:
                continue
            key, _, value = item.partition("=")
            record[key] = unescape(value)
        records.append(record)
    return records


class RawQuery:
    """TeamSpeak 3 raw query: lines of text, every answer ends with an error line."""

    def __init__(self, port):
        try:
            self.sock = socket.create_connection((HOST, port), timeout=TIMEOUT)
        except OSError as exc:
            raise QueryError(f"no raw query on {HOST}:{port} ({exc.strerror or exc})") from None
        self.buffer = b""
        greeting = self._line()
        if greeting != "TS3":
            raise QueryError(f"{HOST}:{port} is not a TeamSpeak 3 raw query")
        self._line()

    def _line(self):
        while b"\n" not in self.buffer:
            try:
                chunk = self.sock.recv(4096)
            except OSError as exc:
                raise QueryError(f"the raw query did not answer ({exc})") from None
            if not chunk:
                raise QueryError("the raw query closed the connection")
            self.buffer += chunk
        line, _, self.buffer = self.buffer.partition(b"\n")
        return line.decode("utf-8", "replace").strip("\r")

    def command(self, text, name):
        """Sends text; returns the data lines, raises on an error id other than 0.

        name is what a failure names (never the text, which may hold the secret).
        """
        self.sock.sendall(text.encode("utf-8") + b"\n")
        data = []
        while True:
            line = self._line()
            if line.startswith("error "):
                status = parse_records(line[len("error "):])[0]
                if status.get("id") != "0":
                    raise QueryError(f"{name} failed: {status.get('msg', '?')} (error id {status.get('id', '?')})",
                                     status.get("id"))
                return data
            if line:
                data.append(line)

    def close(self):
        try:
            self.sock.sendall(b"quit\n")
        except OSError:
            pass
        self.sock.close()


def ts3_session(port, secret):
    query = RawQuery(port)
    query.command(f"login serveradmin {escape(secret)}", "login serveradmin")
    query.command("use sid=1", "use sid=1")
    return query


def ts3_health(port, secret):
    query = ts3_session(port, secret)
    try:
        info = parse_records(" ".join(query.command("serverinfo", "serverinfo")))[0]
    finally:
        query.close()
    return info


def ts3_admin_group(query):
    groups = parse_records(" ".join(query.command("servergrouplist", "servergrouplist")))
    return admin_group(groups)


def ts3_tokenadd(port, secret):
    query = ts3_session(port, secret)
    try:
        sgid = ts3_admin_group(query)
        answer = parse_records(" ".join(query.command(
            f"tokenadd tokentype=0 tokenid1={sgid} tokenid2=0", "tokenadd")))[0]
    finally:
        query.close()
    if not answer.get("token"):
        raise QueryError("tokenadd answered without a token")
    return answer["token"]


def ts6_get(port, secret, path, params=None):
    url = f"http://{HOST}:{port}/1/{path}"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(url, headers={"x-api-key": secret})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as exc:
        raise QueryError(f"{path} answered HTTP {exc.code}") from None
    except (urllib.error.URLError, OSError) as exc:
        reason = getattr(exc, "reason", exc)
        raise QueryError(f"no HTTP query on {HOST}:{port} ({reason})") from None
    except ValueError:
        raise QueryError(f"{path} answered no JSON") from None
    status = payload.get("status", {}) if isinstance(payload, dict) else {}
    if status.get("code", 0) != 0:
        raise QueryError(f"{path} failed: {status.get('message', '?')} (error id {status.get('code')})",
                         status.get("code"))
    body = payload.get("body", []) if isinstance(payload, dict) else []
    return body if isinstance(body, list) else [body]


def ts6_health(port, secret):
    body = ts6_get(port, secret, "serverinfo")
    if not body:
        raise QueryError("serverinfo answered without a server")
    return body[0]


def ts6_tokenadd(port, secret):
    sgid = admin_group(ts6_get(port, secret, "servergrouplist"))
    body = ts6_get(port, secret, "tokenadd", {"tokentype": 0, "tokenid1": sgid, "tokenid2": 0})
    if not body or not body[0].get("token"):
        raise QueryError("tokenadd answered without a token")
    return body[0]["token"]


def ts3_setport(port, secret, voice_port):
    query = RawQuery(port)
    try:
        query.command(f"login serveradmin {escape(secret)}", "login serveradmin")
        try:
            query.command("use sid=1", "use sid=1")
        except QueryError as exc:
            if exc.code == INVALID_SERVER_ID:
                raise NoServerOne(str(exc)) from None
            raise
        info = parse_records(" ".join(query.command("serverinfo", "serverinfo")))[0]
        current = int(info.get("virtualserver_port", 0))
        if current != voice_port:
            query.command(f"serveredit virtualserver_port={voice_port}", "serveredit")
    finally:
        query.close()
    return current


def ts6_setport(port, secret, voice_port):
    try:
        body = ts6_get(port, secret, "serverinfo")
    except QueryError as exc:
        if exc.code == INVALID_SERVER_ID:
            raise NoServerOne(str(exc)) from None
        raise
    if not body:
        raise QueryError("serverinfo answered without a server")
    current = int(body[0].get("virtualserver_port", 0))
    if current != voice_port:
        ts6_get(port, secret, "serveredit", {"virtualserver_port": voice_port})
    return current


def admin_group(groups):
    """The sgid of the regular (type 1) group named Server Admin."""
    for group in groups:
        if group.get("name") == "Server Admin" and str(group.get("type")) == "1":
            return group["sgid"]
    raise QueryError("the server has no regular group named Server Admin")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--edition", choices=["ts3", "ts6"], required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--voice-port", type=int, help="setport: the port virtual server 1 must listen on")
    parser.add_argument("command", choices=["health", "tokenadd", "setport"])
    args = parser.parse_args()
    if args.command == "setport" and not args.voice_port:
        parser.error("setport needs --voice-port")
    secret = os.environ.get("TEAMSPEAK_QUERY_SECRET", "")
    if not secret:
        print("TEAMSPEAK_QUERY_SECRET is not set", file=sys.stderr)
        return 1
    try:
        if args.command == "health":
            info = (ts3_health if args.edition == "ts3" else ts6_health)(args.port, secret)
            status = info.get("virtualserver_status", "")
            if status != "online":
                raise QueryError(f"the virtual server is {status or 'in no known state'}, not online")
            print(json.dumps({
                "ok": True,
                "version": str(info.get("virtualserver_version", "")).split(" ")[0],
                "voice_port": int(info.get("virtualserver_port", 0)),
            }))
        elif args.command == "setport":
            current = (ts3_setport if args.edition == "ts3" else ts6_setport)(args.port, secret, args.voice_port)
            print(json.dumps({"port": current, "changed": current != args.voice_port}))
        else:
            print((ts3_tokenadd if args.edition == "ts3" else ts6_tokenadd)(args.port, secret))
    except NoServerOne as exc:
        print(f"the server has no virtual server with id 1 ({exc}); the role runs only virtual server 1",
              file=sys.stderr)
        return 2
    except QueryError as exc:
        print(str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
