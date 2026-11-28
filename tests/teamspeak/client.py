#!/usr/bin/env python3
"""Query client of the teamspeak suite, run inside the test host.

    TEAMSPEAK_QUERY_SECRET=... client.py --edition ts3|ts6 --port PORT COMMAND [ARGS]

Written apart from the role's helper, so the suite does not check the role
with the role's own code. The secret (TS3 admin password, TS6 API key) comes
from the environment. Commands (exit 0 for yes, 1 for no or a failure):

    login-ok                   the secret logs in as serveradmin
    channelcreate NAME         makes a permanent channel, prints its cid
    channelexists NAME         a channel of that name exists
    setport PORT               puts virtual server 1 on voice port PORT
    fileexists CID NAME        the channel's file list holds NAME (ts3); for
                               ts6, whose API key cannot list files over
                               HTTP, the channel CID exists and NAME is in
                               its directory below --data-dir on disk
"""

import argparse
import json
import os
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request

ESCAPES = [("\\", "\\\\"), ("/", "\\/"), (" ", "\\s"), ("|", "\\p")]


def escape(value):
    for char, code in ESCAPES:
        value = value.replace(char, code)
    return value


def unescape(value):
    for char, code in reversed(ESCAPES):
        value = value.replace(code, char)
    return value


def records(lines):
    out = []
    for part in " ".join(lines).split("|"):
        record = {}
        for item in part.split():
            key, _, value = item.partition("=")
            record[key] = unescape(value)
        out.append(record)
    return out


class Failed(Exception):
    pass


class Raw:
    def __init__(self, port, secret):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.file = self.sock.makefile("rb")
        self.file.readline()
        self.file.readline()
        self.run(f"login serveradmin {escape(secret)}")
        self.run("use sid=1")

    def run(self, command):
        self.sock.sendall(command.encode() + b"\n")
        data = []
        while True:
            raw = self.file.readline()
            if not raw:
                raise Failed("connection closed")
            line = raw.decode("utf-8", "replace").strip()
            if line.startswith("error "):
                status = records([line[len("error "):]])[0]
                if status.get("id") == "1281":  # database empty result set
                    return []
                if status.get("id") != "0":
                    raise Failed(status.get("msg", "?"))
                return records(data) if data else []
            if line:
                data.append(line)


class Http:
    def __init__(self, port, secret):
        self.port = port
        self.secret = secret
        self.run("serverinfo")

    def run(self, command, **params):
        url = f"http://127.0.0.1:{self.port}/1/{command}"
        if params:
            url += "?" + urllib.parse.urlencode(params)
        request = urllib.request.Request(url, headers={"x-api-key": self.secret})
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                payload = json.load(response)
        except urllib.error.HTTPError as exc:
            try:
                message = json.load(exc).get("status", {}).get("message", "")
            except ValueError:
                message = ""
            raise Failed(f"HTTP {exc.code} {message}".strip()) from None
        code = payload.get("status", {}).get("code", 0)
        if code == 1281:
            return []
        if code != 0:
            raise Failed(payload.get("status", {}).get("message", "?"))
        body = payload.get("body", [])
        return body if isinstance(body, list) else [body]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--edition", choices=["ts3", "ts6"], required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--data-dir", help="ts6 fileexists: the server's data directory on the host")
    parser.add_argument("command", choices=["login-ok", "channelcreate", "channelexists", "fileexists", "setport"])
    parser.add_argument("args", nargs="*")
    args = parser.parse_args()
    secret = os.environ["TEAMSPEAK_QUERY_SECRET"]
    try:
        query = (Raw if args.edition == "ts3" else Http)(args.port, secret)
        if args.command == "login-ok":
            return 0
        if args.command == "channelcreate":
            if args.edition == "ts3":
                answer = query.run(f"channelcreate channel_name={escape(args.args[0])} channel_flag_permanent=1")
            else:
                answer = query.run("channelcreate", channel_name=args.args[0], channel_flag_permanent=1)
            print(answer[0]["cid"])
            return 0
        if args.command == "setport":
            if args.edition == "ts3":
                query.run(f"serveredit virtualserver_port={int(args.args[0])}")
            else:
                query.run("serveredit", virtualserver_port=int(args.args[0]))
            return 0
        if args.command == "channelexists":
            channels = query.run("channellist")
            return 0 if any(c.get("channel_name") == args.args[0] for c in channels) else 1
        cid, name = args.args
        if args.edition == "ts6":
            if not args.data_dir:
                raise Failed("ts6 fileexists needs --data-dir")
            channels = query.run("channellist")
            if not any(str(c.get("cid")) == cid for c in channels):
                return 1
            path = os.path.join(args.data_dir, "files", "virtualserver_1", f"channel_{cid}", name)
            return 0 if os.path.isfile(path) else 1
        files = query.run(f"ftgetfilelist cid={cid} cpw= path=\\/")
        return 0 if any(f.get("name") == name for f in files) else 1
    except (Failed, OSError) as exc:
        print(f"{args.command}: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
