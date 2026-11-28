#!/usr/bin/env python3
"""The import of an existing TeamSpeak server's data (the teamspeak role).

    teamspeak_import.py check EDITION SOURCE
    teamspeak_import.py copy EDITION SOURCE DATA_DIR UID

Run as root on the target host, standard library only. The import takes the
entries a server keeps in its data directory (the same names for a native
install and a container):

    files/                         the channels' files (a directory)
    <db>, <db>-wal, <db>-shm       the database (ts3server.sqlitedb or
                                   tsserver.sqlitedb)
    licensekey.dat, ssh_host_rsa_key
    query_ip_allowlist.txt         also the older query_ip_whitelist.txt
    query_ip_denylist.txt          also the older query_ip_blacklist.txt

Everything else (logs/ above all) is left out. Symbolic links are never
followed: a source with one among these entries is refused by the role.

check changes nothing and prints one JSON line:
    isdir        SOURCE is a directory
    db           {"ts3": bool, "ts6": bool}: the editions' database files
                 exist (of any type)
    symlinks     symbolic links among the entries the import takes
    wrong_type   entries that are not what the import expects (files/ a
                 directory, everything else a regular file)
    unreadable   entries root cannot read
    license      SOURCE holds licensekey.dat
    left_out     the entries of SOURCE the import does not take

copy copies the entries into DATA_DIR, owned UID:UID, directories 0750 or
0700 and files 0640 or 0600 (group access only where the source had it, no
access for others), times kept, the database last. Each file is written
beside its place and renamed into it. The allowlists are not copied: their
entries (both names, in that order, without blank lines and comments) are
printed for the role, which writes the allowlist with its own entries. The
denylists are merged into query_ip_denylist.txt. Prints one JSON line:
    copied       the entries copied
    allowlist    the entries of the imported allowlists
    left_out     as for check
"""

import json
import os
import shutil
import stat
import sys

DB = {"ts3": "ts3server.sqlitedb", "ts6": "tsserver.sqlitedb"}
ALLOWLISTS = ["query_ip_allowlist.txt", "query_ip_whitelist.txt"]
DENYLISTS = ["query_ip_denylist.txt", "query_ip_blacklist.txt"]
DENYLIST = DENYLISTS[0]
TEMP = ".teamspeak-import"


class Refused(Exception):
    pass


def plain_files(edition):
    """The regular files the import copies, the database last."""
    db = DB[edition]
    return ["licensekey.dat", "ssh_host_rsa_key", db + "-wal", db + "-shm", db]


def taken(edition):
    return ["files"] + plain_files(edition) + ALLOWLISTS + DENYLISTS


def walk(path, found):
    """Fills found with what is wrong below the directory path."""
    try:
        entries = sorted(os.scandir(path), key=lambda e: e.name)
    except OSError:
        found["unreadable"].append(path)
        return
    for entry in entries:
        if entry.is_symlink():
            found["symlinks"].append(entry.path)
        elif entry.is_dir(follow_symlinks=False):
            walk(entry.path, found)
        elif entry.is_file(follow_symlinks=False):
            readable(entry.path, found)
        else:
            found["wrong_type"].append(entry.path)


def readable(path, found):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.read(fd, 1)
        finally:
            os.close(fd)
    except OSError:
        found["unreadable"].append(path)


def left_out(edition, source):
    try:
        names = os.listdir(source)
    except OSError:
        return []
    return sorted(set(names) - set(taken(edition)))


def check(edition, source):
    found = {
        "isdir": os.path.isdir(source),
        "db": {e: os.path.lexists(os.path.join(source, f)) for e, f in DB.items()},
        "symlinks": [],
        "wrong_type": [],
        "unreadable": [],
        "license": os.path.lexists(os.path.join(source, "licensekey.dat")),
        "left_out": left_out(edition, source),
    }
    if not found["isdir"]:
        return found
    try:
        os.listdir(source)
    except OSError:
        found["unreadable"].append(source)
        return found
    for name in taken(edition):
        path = os.path.join(source, name)
        if not os.path.lexists(path):
            continue
        mode = os.lstat(path).st_mode
        if stat.S_ISLNK(mode):
            found["symlinks"].append(path)
        elif name == "files":
            if stat.S_ISDIR(mode):
                walk(path, found)
            else:
                found["wrong_type"].append(path)
        elif stat.S_ISREG(mode):
            readable(path, found)
        else:
            found["wrong_type"].append(path)
    return found


def copy_file(src, dest, uid):
    st = os.lstat(src)
    if not stat.S_ISREG(st.st_mode):
        raise Refused(f"{src} is not a regular file")
    mode = 0o640 if st.st_mode & 0o040 else 0o600
    temp = dest + TEMP
    fd_in = os.open(src, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd_in, "rb") as file_in:
        fd_out = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd_out, "wb") as file_out:
            shutil.copyfileobj(file_in, file_out)
            file_out.flush()
            os.fchown(fd_out, uid, uid)
            os.fchmod(fd_out, mode)
            os.fsync(fd_out)
    os.utime(temp, ns=(st.st_atime_ns, st.st_mtime_ns), follow_symlinks=False)
    os.replace(temp, dest)


def copy_dir(src, dest, uid):
    st = os.lstat(src)
    if not stat.S_ISDIR(st.st_mode):
        raise Refused(f"{src} is not a directory")
    if not os.path.lexists(dest):
        os.mkdir(dest, 0o700)
    elif os.path.islink(dest) or not os.path.isdir(dest):
        raise Refused(f"{dest} exists and is not a directory")
    os.chown(dest, uid, uid, follow_symlinks=False)
    os.chmod(dest, 0o750 if st.st_mode & 0o050 else 0o700)
    for entry in sorted(os.scandir(src), key=lambda e: e.name):
        target = os.path.join(dest, entry.name)
        if entry.is_symlink():
            raise Refused(f"{entry.path} is a symbolic link")
        if entry.is_dir(follow_symlinks=False):
            copy_dir(entry.path, target, uid)
        elif entry.is_file(follow_symlinks=False):
            copy_file(entry.path, target, uid)
        else:
            raise Refused(f"{entry.path} is neither a file nor a directory")
    os.utime(dest, ns=(st.st_atime_ns, st.st_mtime_ns), follow_symlinks=False)


def list_entries(source, names):
    """The entries of the list files among names, in order, once each."""
    out = []
    present = False
    for name in names:
        path = os.path.join(source, name)
        if not os.path.lexists(path):
            continue
        present = True
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as file:
            for line in file:
                line = line.strip()
                if line and not line.startswith("#") and line not in out:
                    out.append(line)
    return present, out


def write_list(path, entries, uid):
    temp = path + TEMP
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o640)
    with os.fdopen(fd, "w", encoding="utf-8") as file:
        file.write("".join(entry + "\n" for entry in entries))
        file.flush()
        os.fchown(fd, uid, uid)
        os.fchmod(fd, 0o640)
        os.fsync(fd)
    os.replace(temp, path)


def copy(edition, source, data_dir, uid):
    copied = []
    if os.path.lexists(os.path.join(source, "files")):
        copy_dir(os.path.join(source, "files"), os.path.join(data_dir, "files"), uid)
        copied.append("files")
    present, denylist = list_entries(source, DENYLISTS)
    if present:
        write_list(os.path.join(data_dir, DENYLIST), denylist, uid)
        copied.append(DENYLIST)
    for name in plain_files(edition):
        if os.path.lexists(os.path.join(source, name)):
            copy_file(os.path.join(source, name), os.path.join(data_dir, name), uid)
            copied.append(name)
    _, allowlist = list_entries(source, ALLOWLISTS)
    return {"copied": copied, "allowlist": allowlist, "left_out": left_out(edition, source)}


def main(argv):
    if len(argv) == 3 and argv[0] == "check" and argv[1] in DB:
        print(json.dumps(check(argv[1], argv[2])))
        return 0
    if len(argv) == 5 and argv[0] == "copy" and argv[1] in DB:
        try:
            print(json.dumps(copy(argv[1], argv[2], argv[3], int(argv[4]))))
        except (Refused, OSError) as exc:
            print(f"Error: {exc}", file=sys.stderr)
            return 1
        return 0
    print(__doc__.strip().splitlines()[2], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
