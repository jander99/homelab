#!/usr/bin/env python3
"""Send a BitTorrent DHT ping to the public bootstrap nodes and report replies.

Used by verify-server.sh inside a throwaway pod pinned to one gluetun server.
Exit code 0 when at least one bootstrap node replies, 1 otherwise.
"""

import os
import socket
import sys
import time

BOOTSTRAP = [
    ("router.bittorrent.com", 6881),
    ("dht.transmissionbt.com", 6881),
    ("router.utorrent.com", 6881),
]


def ping(host: str, port: int, node_id: bytes, timeout: float = 5.0) -> bool:
    # bencoded ping query: {"a": {"id": <20 bytes>}, "q": "ping", "t": "aa", "y": "q"}
    query = b"d1:ad2:id20:" + node_id + b"e1:q4:ping1:t2:aa1:y1:qe"
    try:
        infos = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_DGRAM)
    except OSError as exc:
        print(f"{host}:{port} resolve failed: {exc}")
        return False
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(timeout)
    try:
        for family, socktype, proto, _, sockaddr in infos:
            sock.sendto(query, sockaddr)
            try:
                data, _ = sock.recvfrom(2048)
            except socket.timeout:
                continue
            # A reply has {"r": ..., "t": ..., "y": "r"}.
            if b"1:y1:r" in data:
                return True
    except OSError as exc:
        print(f"{host}:{port} failed: {exc}")
        return False
    finally:
        sock.close()
    print(f"{host}:{port} no reply")
    return False


def main() -> int:
    for attempt in range(1, 4):
        node_id = os.urandom(20)
        replies = sum(1 for host, port in BOOTSTRAP if ping(host, port, node_id))
        print(f"DHT replies (attempt {attempt}): {replies}/{len(BOOTSTRAP)}")
        if replies > 0:
            return 0
        time.sleep(2)
    return 1


if __name__ == "__main__":
    sys.exit(main())
