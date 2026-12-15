#!/usr/bin/env python3
"""
Test de connexion réel sur l'authserver (protocole WoW 3.3.5a / build 12340) :
  1. AUTH_LOGON_CHALLENGE  2. AUTH_LOGON_PROOF (SRP6)  3. REALM_LIST
Vérifie que le compte fonctionne et que le royaume annonce la bonne adresse.
"""
import argparse
import hashlib
import os
import socket
import struct
import sys
import time

N_EXPECTED = int("894B645E89E1535BBDAD5B8B290650530801B18EBFBF5E8FAB3C82872A3E9BB7", 16)


def sha1(*parts: bytes) -> bytes:
    h = hashlib.sha1()
    for p in parts:
        h.update(p)
    return h.digest()


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError(f"connexion fermée par le serveur ({len(buf)}/{n} octets)")
        buf += chunk
    return buf


def interleave(s_bytes: bytes) -> bytes:
    p = 0
    while p < 32 and s_bytes[p] == 0:
        p += 1
    if p & 1:
        p += 1
    p //= 2
    even = bytes(s_bytes[2 * i] for i in range(16))
    odd = bytes(s_bytes[2 * i + 1] for i in range(16))
    h0, h1 = sha1(even[p:]), sha1(odd[p:])
    out = bytearray(40)
    for i in range(20):
        out[2 * i], out[2 * i + 1] = h0[i], h1[i]
    return bytes(out)


def login_and_list(host: str, port: int, user: str, password: str) -> bytes:
    ident = user.upper().encode()
    secret = password.upper().encode()
    sock = socket.create_connection((host, port), timeout=20)

    body = (b"WoW\x00" + bytes([3, 3, 5]) + struct.pack("<H", 12340) + b"68x\x00" + b"niW\x00" + b"SUne"
            + struct.pack("<I", 0) + bytes([127, 0, 0, 1]) + bytes([len(ident)]) + ident)
    sock.sendall(struct.pack("<BBH", 0x00, 0x08, len(body)) + body)

    head = recv_exact(sock, 3)
    if head[0] != 0x00 or head[2] != 0x00:
        raise RuntimeError(f"AUTH_LOGON_CHALLENGE refusé (code {head[2]}) : compte inexistant ?")
    b_pub = recv_exact(sock, 32)
    g_bytes = recv_exact(sock, recv_exact(sock, 1)[0])
    n_bytes = recv_exact(sock, recv_exact(sock, 1)[0])
    salt = recv_exact(sock, 32)
    recv_exact(sock, 16)
    flags = recv_exact(sock, 1)[0]
    if flags:
        raise RuntimeError(f"options de sécurité inattendues (flags={flags})")

    n = int.from_bytes(n_bytes, "little")
    g = int.from_bytes(g_bytes, "little")
    if n != N_EXPECTED:
        raise RuntimeError("module N inattendu")
    a = int.from_bytes(os.urandom(32), "little") % n
    a_pub = pow(g, a, n).to_bytes(32, "little")
    u = int.from_bytes(sha1(a_pub, b_pub), "little")
    x = int.from_bytes(sha1(salt, sha1(ident + b":" + secret)), "little")
    s_val = pow((int.from_bytes(b_pub, "little") - 3 * pow(g, x, n)) % n, a + u * x, n)
    key = interleave(s_val.to_bytes(32, "little"))
    ng = bytes(p ^ q for p, q in zip(sha1(n_bytes), sha1(g_bytes)))
    m1 = sha1(ng, sha1(ident), salt, a_pub, b_pub, key)

    sock.sendall(bytes([0x01]) + a_pub + m1 + bytes(20) + bytes([0, 0]))
    res = recv_exact(sock, 2)
    if res[0] != 0x01 or res[1] != 0x00:
        raise RuntimeError(f"AUTH_LOGON_PROOF refusé (code {res[1]}) : mauvais mot de passe ?")
    m2 = recv_exact(sock, 30)[:20]
    if m2 != sha1(a_pub, m1, key):
        raise RuntimeError("preuve M2 du serveur invalide")

    sock.sendall(bytes([0x10]) + bytes(4))
    head = recv_exact(sock, 3)
    payload = recv_exact(sock, struct.unpack("<H", head[1:3])[0])
    sock.close()
    return payload


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=3724)
    parser.add_argument("--user", required=True)
    parser.add_argument("--password", required=True)
    parser.add_argument("--expect", action="append", default=[], help="texte attendu dans la liste des royaumes")
    parser.add_argument("--retries", type=int, default=12)
    args = parser.parse_args()

    last = None
    for attempt in range(1, args.retries + 1):
        try:
            payload = login_and_list(args.host, args.port, args.user, args.password)
            missing = [e for e in args.expect if e.encode() not in payload]
            if missing:
                raise RuntimeError(f"absent de la liste des royaumes : {missing} (reçu : {payload!r})")
            print(f"OK : connexion SRP6 de {args.user.upper()} réussie, royaume annoncé : {args.expect}")
            return
        except Exception as exc:  # noqa: BLE001
            last = exc
            print(f"essai {attempt}/{args.retries} : {exc}", file=sys.stderr)
            time.sleep(10)
    sys.exit(f"ÉCHEC : {last}")


if __name__ == "__main__":
    main()
