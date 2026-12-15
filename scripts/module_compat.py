#!/usr/bin/env python3
"""Compatibilité du SQL des modules avec le schéma actuel d'AzerothCore.

Depuis le 8 décembre 2026 (azerothcore-wotlk #27716), les tables playercreateinfo,
playercreateinfo_action et playercreateinfo_item utilisent des masques raceMask/classMask
au lieu des colonnes race/class. Les modules pas encore mis à jour (ex. le fichier
player_starting_skillbars.sql de mod-individual-progression) échouent alors à l'import :
« Unknown column 'class' ».

Ce script convertit, dans le SQL des modules, les instructions qui écrivent ces tables avec
l'ancien schéma, uniquement si le core utilise le nouveau :
  INSERT [IGNORE] INTO t (`race`, `class`, ...) VALUES ...
      -> table temporaire avec race/class, puis INSERT ... SELECT avec 1 << (race - 1)
  DELETE FROM t WHERE `class` IN (...) / `race` = n ...
      -> conditions équivalentes sur les masques
Un fichier contenant une autre forme (UPDATE, colonnes non nommées...) n'est pas modifié
et un avertissement est affiché. Quand l'auteur du module corrige son SQL, plus rien ne
correspond et le fichier d'origine est utilisé tel quel.

Usage : module_compat.py <sources du core> <dossier des modules>
"""
import pathlib
import re
import sys

TABLES = ("playercreateinfo", "playercreateinfo_action", "playercreateinfo_item")
MARK = "-- [egg AzerothCore] converti automatiquement vers raceMask/classMask (module_compat.py)\n"
COL = r"`?(race|class)`?"


def core_uses_masks(core: pathlib.Path, table: str) -> bool:
    base = core / "data/sql/base/db_world" / f"{table}.sql"
    if base.is_file() and "`raceMask`" in base.read_text(errors="replace"):
        return True
    pat = re.compile(rf"ALTER\s+TABLE\s+`?{table}`?\s+[^;]*DROP\s+COLUMN\s+`?race`?", re.I | re.S)
    for f in sorted((core / "data/sql/updates/db_world").glob("*.sql")):
        txt = f.read_text(errors="replace")
        if table in txt and pat.search(txt):
            return True
    return False


def split_statements(sql: str):
    """Découpe en instructions (séparateur ; hors chaînes et commentaires)."""
    out, cur, i, n = [], [], 0, len(sql)
    quote = None
    while i < n:
        c = sql[i]
        if quote:
            cur.append(c)
            if c == "\\" and i + 1 < n:
                cur.append(sql[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in ("'", '"', "`"):
            quote = c
            cur.append(c)
        elif sql.startswith("--", i) or c == "#":
            j = sql.find("\n", i)
            j = n if j < 0 else j + 1
            cur.append(sql[i:j])
            i = j
            continue
        elif sql.startswith("/*", i):
            j = sql.find("*/", i + 2)
            j = n if j < 0 else j + 2
            cur.append(sql[i:j])
            i = j
            continue
        elif c == ";":
            cur.append(c)
            out.append("".join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    if "".join(cur).strip():
        out.append("".join(cur))
    return out


def mask_of(ids):
    m = 0
    for v in ids:
        v = int(v)
        if v > 0:
            m |= 1 << (v - 1)
    return m


def convert_where(cond: str):
    def in_list(mo):
        col, ids = mo.group(1).lower(), re.findall(r"\d+", mo.group(2))
        return f"(`{col}Mask` & {mask_of(ids)}) <> 0"

    def equal(mo):
        col, v = mo.group(1).lower(), int(mo.group(2))
        return f"`{col}Mask` = 0" if v == 0 else f"(`{col}Mask` & {1 << (v - 1)}) <> 0"

    cond = re.sub(rf"{COL}\s+IN\s*\(([\d\s,]+)\)", in_list, cond, flags=re.I)
    cond = re.sub(rf"{COL}\s*=\s*(\d+)", equal, cond, flags=re.I)
    if re.search(r"`(race|class)`|\b(race|class)\b", cond, re.I):
        return None
    return cond


def convert_statement(stmt: str, tables, counter):
    """Retourne (nouvelle instruction, modifiée ?) ; None si forme non gérée."""
    body = re.sub(r"^(\s*(--[^\n]*\n|/\*.*?\*/|\s)*)", "", stmt, flags=re.S)
    lead = stmt[: len(stmt) - len(body)]
    tbl = "|".join(tables)

    mo = re.match(rf"INSERT\s+(IGNORE\s+)?INTO\s+`?({tbl})`?\s*\(([^)]*)\)\s*VALUES\s*(.*?);?\s*$", body, re.I | re.S)
    if mo:
        ignore, table, cols_raw, values = mo.group(1) or "", mo.group(2), mo.group(3), mo.group(4)
        cols = [c.strip().strip("`") for c in cols_raw.split(",")]
        low = [c.lower() for c in cols]
        if "race" not in low and "class" not in low:
            return stmt, False
        counter[0] += 1
        tmp = f"egg_compat_{counter[0]}"
        rest = [c for c in cols if c.lower() not in ("race", "class")]
        sel = ([("IF(`race` = 0, 0, 1 << (`race` - 1))" if "race" in low else "0")]
               + [("IF(`class` = 0, 0, 1 << (`class` - 1))" if "class" in low else "0")]
               + [f"`{c}`" for c in rest])
        new = (
            f"{lead}DROP TEMPORARY TABLE IF EXISTS `{tmp}`;\n"
            f"CREATE TEMPORARY TABLE `{tmp}` SELECT * FROM `{table}` LIMIT 0;\n"
            f"ALTER TABLE `{tmp}` ADD COLUMN `race` INT UNSIGNED NOT NULL DEFAULT 0,"
            f" ADD COLUMN `class` INT UNSIGNED NOT NULL DEFAULT 0;\n"
            f"INSERT INTO `{tmp}` ({', '.join('`' + c + '`' for c in cols)}) VALUES {values.rstrip().rstrip(';')};\n"
            f"INSERT {ignore}INTO `{table}` (`raceMask`, `classMask`{''.join(', `' + c + '`' for c in rest)})\n"
            f"    SELECT {', '.join(sel)} FROM `{tmp}`;\n"
            f"DROP TEMPORARY TABLE `{tmp}`;"
        )
        return new, True

    mo = re.match(rf"DELETE\s+FROM\s+`?({tbl})`?\s+WHERE\s+(.*?);?\s*$", body, re.I | re.S)
    if mo:
        if not re.search(r"\b(race|class)\b", mo.group(2), re.I):
            return stmt, False
        cond = convert_where(mo.group(2))
        if cond is None:
            return None
        return f"{lead}DELETE FROM `{mo.group(1)}` WHERE {cond.strip()};", True

    if re.search(rf"\b({tbl})\b", body, re.I) and re.search(r"\b(race|class)\b", body, re.I):
        return None  # autre forme (UPDATE, INSERT sans colonnes...) : non gérée
    return stmt, False


def convert_file(path: pathlib.Path, tables) -> str:
    sql = path.read_text(errors="replace")
    if MARK in sql or not re.search(rf"\b({'|'.join(tables)})\b", sql, re.I):
        return "unchanged"
    counter, out, changed = [0], [], False
    for stmt in split_statements(sql):
        res = convert_statement(stmt, tables, counter)
        if res is None:
            return "unsupported"
        out.append(res[0])
        changed |= res[1]
    if not changed:
        return "unchanged"
    path.write_text(MARK + "".join(out) + "\n")
    return "converted"


def main():
    core, modules = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    tables = [t for t in TABLES if core_uses_masks(core, t)]
    if not tables or not modules.is_dir():
        return 0
    for f in sorted(modules.glob("*/data/sql/**/*.sql")):
        status = convert_file(f, tables)
        rel = f.relative_to(modules)
        if status == "converted":
            print(f"[AzerothCore] Compatibilité : {rel} converti vers raceMask/classMask (nouveau schéma AzerothCore)")
        elif status == "unsupported":
            print(f"[AzerothCore] ATTENTION : {rel} utilise l'ancien schéma race/class et n'a pas pu être converti :"
                  " l'import SQL de ce module risque d'échouer (mettez le module à jour).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
