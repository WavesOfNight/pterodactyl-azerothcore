#!/usr/bin/env python3
"""
AzerothCore - génère le SQL de création / mise à jour d'un compte (SRP6).

Reproduit exactement AccountMgr::CreateAccount d'AzerothCore :
  - nom et mot de passe en MAJUSCULES (lettres latines)
  - sel aléatoire de 32 octets
  - vérificateur v = g ^ H(sel | H(NOM:MOTDEPASSE)) mod N   (petit-boutiste, 32 octets)

Usage :
  create_account.py --username admin --password secret [--gmlevel 3] [--mode create|update]
  -> écrit les requêtes SQL sur la sortie standard (à envoyer dans la base auth)
"""
import argparse
import hashlib
import os
import sys

N = int("894B645E89E1535BBDAD5B8B290650530801B18EBFBF5E8FAB3C82872A3E9BB7", 16)
G = 7
MAX_ACCOUNT_STR = 16
MAX_PASS_STR = 16


def calculate_verifier(username: str, password: str, salt: bytes) -> bytes:
    h1 = hashlib.sha1(f"{username}:{password}".encode("utf-8")).digest()
    h2 = hashlib.sha1(salt + h1).digest()
    return pow(G, int.from_bytes(h2, "little"), N).to_bytes(32, "little")


def sql_str(value: str) -> str:
    return "'" + value.replace("\\", "\\\\").replace("'", "''") + "'"


def validate(name: str, value: str, max_len: int) -> None:
    if not value or len(value) > max_len:
        sys.exit(f"{name} : 1 à {max_len} caractères requis")
    if not all(33 <= ord(c) <= 126 for c in value) or any(c in "'\"\\;" for c in value):
        sys.exit(f"{name} : caractères ASCII sans espace ni ' \" \\ ; uniquement")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--username", required=True)
    parser.add_argument("--password", required=True)
    parser.add_argument("--gmlevel", type=int, default=0, help="0 joueur, 1 modérateur, 2 MJ, 3 administrateur")
    parser.add_argument("--mode", choices=("create", "update"), default="create")
    args = parser.parse_args()

    validate("Nom de compte", args.username, MAX_ACCOUNT_STR)
    validate("Mot de passe", args.password, MAX_PASS_STR)
    if not 0 <= args.gmlevel <= 3:
        sys.exit("gmlevel doit être entre 0 et 3")

    username = args.username.upper()
    password = args.password.upper()
    salt = os.urandom(32)
    verifier = calculate_verifier(username, password, salt)
    user_sql = sql_str(username)

    out = []
    if args.mode == "create":
        out.append(
            "INSERT INTO account (username, salt, verifier, expansion, reg_mail, email, joindate) "
            f"SELECT {user_sql}, X'{salt.hex()}', X'{verifier.hex()}', 2, '', '', NOW() FROM DUAL "
            f"WHERE NOT EXISTS (SELECT 1 FROM account WHERE username = {user_sql});"
        )
    else:
        out.append(
            f"UPDATE account SET salt = X'{salt.hex()}', verifier = X'{verifier.hex()}', "
            f"session_key = NULL WHERE username = {user_sql};"
        )
    out.append(f"SET @acc_id := (SELECT id FROM account WHERE username = {user_sql});")
    if args.gmlevel > 0:
        out.append("DELETE FROM account_access WHERE id = @acc_id AND RealmID = -1;")
        out.append(
            f"INSERT INTO account_access (id, gmlevel, RealmID, comment) "
            f"VALUES (@acc_id, {args.gmlevel}, -1, 'Pterodactyl egg');"
        )
    out.append(
        "INSERT INTO realmcharacters (realmid, acctid, numchars) "
        "SELECT realmlist.id, account.id, 0 FROM realmlist, account "
        "LEFT JOIN realmcharacters ON acctid = account.id WHERE acctid IS NULL;"
    )
    print("\n".join(out))


if __name__ == "__main__":
    main()
