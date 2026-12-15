#!/usr/bin/env python3
"""Envoie une commande sur l'entrée standard d'un conteneur, comme le fait Wings (console du panel)."""
import sys
import time

import docker


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("usage : send_command.py <conteneur> <commande>")
    container = docker.from_env().containers.get(sys.argv[1])
    sock = container.attach_socket(params={"stdin": 1, "stream": 1})
    raw = getattr(sock, "_sock", sock)
    raw.sendall((sys.argv[2] + "\n").encode())
    time.sleep(1)
    raw.close()
    print(f"commande envoyée à {sys.argv[1]} : {sys.argv[2]}")


if __name__ == "__main__":
    main()
