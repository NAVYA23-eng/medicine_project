import csv
import glob
import os
import re
import sqlite3

from knowledge import (FORM_WORDS, KB_FILE, UNIT_WORDS, norm_generic,
                       parse_composition)

csv.field_size_limit(10_000_000)
RANK = {"major": 3, "moderate": 2, "minor": 1}


def base_name(name):
    words = [w for w in re.findall(r"[a-z]+", name.lower())
             if w not in FORM_WORDS and w not in UNIT_WORDS]
    return " ".join(words[:3])


def pick(header, exact=(), contains=(), avoid=()):
    low = [h.strip().lower() for h in header]
    for e in exact:
        if e in low:
            return low.index(e)
    for i, h in enumerate(low):
        if any(c in h for c in contains) and not any(a in h for a in avoid):
            return i
    return None


def import_medicines(con):
    files = glob.glob(os.path.join("data", "medicines", "*.csv"))
    if not files:
        print("No CSV found in data\\medicines")
        return
    brands, generics = {}, {}
    for path in files:
        with open(path, newline="", encoding="utf-8", errors="replace") as f:
            reader = csv.reader(f)
            header = next(reader)
            name_i = pick(header, exact=("name", "product_name", "medicine_name"),
                          contains=("name",), avoid=("manufactur", "company"))
            comp_is = [i for i, h in enumerate(header) if "composition" in h.lower()]
            if name_i is None or not comp_is:
                print("Could not find name/composition columns in", path, header)
                continue
            for row in reader:
                if len(row) <= name_i:
                    continue
                base = base_name(row[name_i])
                if len(base) < 3 or base in brands:
                    continue
                shown, norm = [], []
                for i in comp_is:
                    if i < len(row):
                        for part in re.split(r"\s*\+\s*|;", row[i]):
                            s, n = parse_composition(part)
                            if n and n not in norm:
                                shown.append(s)
                                norm.append(n)
                brands[base] = (shown, norm)
                for s, n in zip(shown, norm):
                    generics.setdefault(n, s)
    for base in list(brands):  # "augmentin duo" also answers to "augmentin"
        first = base.split(" ")[0]
        if len(first) >= 3 and first not in brands:
            brands[first] = brands[base]
    con.executemany("INSERT INTO brands VALUES (?,?,?)",
                    [(b, "|".join(s), "|".join(n)) for b, (s, n) in brands.items()])
    con.executemany("INSERT INTO generics VALUES (?,?)", list(generics.items()))
    print("Medicine names:", len(brands), "| generic ingredients:", len(generics))


def import_ddinter(con):
    files = glob.glob(os.path.join("data", "ddinter", "*.csv"))
    if not files:
        print("No CSV found in data\\ddinter")
        return
    pairs, drugs = {}, set()
    for path in files:
        with open(path, newline="", encoding="utf-8", errors="replace") as f:
            reader = csv.reader(f)
            header = next(reader)
            a_i = pick(header, exact=("drug_a",), contains=("drug_a", "druga"))
            b_i = pick(header, exact=("drug_b",), contains=("drug_b", "drugb"))
            l_i = pick(header, exact=("level",), contains=("level", "severity"))
            if None in (a_i, b_i, l_i):
                print("Could not find Drug_A / Drug_B / Level columns in", path, header)
                continue
            for row in reader:
                if len(row) <= max(a_i, b_i, l_i):
                    continue
                a, b = norm_generic(row[a_i]), norm_generic(row[b_i])
                if not a or not b or a == b:
                    continue
                drugs.add(a)
                drugs.add(b)
                level = row[l_i].strip().lower()
                if RANK.get(level, 0) == 0:
                    continue
                key = tuple(sorted((a, b)))
                if RANK.get(pairs.get(key), 0) < RANK[level]:
                    pairs[key] = level
    con.executemany("INSERT INTO interactions VALUES (?,?,?)",
                    [(a, b, lv) for (a, b), lv in pairs.items()])
    con.executemany("INSERT INTO drugs VALUES (?)", [(d,) for d in drugs])
    print("Interaction pairs:", len(pairs), "| drugs:", len(drugs))


if __name__ == "__main__":
    if os.path.exists(KB_FILE):
        os.remove(KB_FILE)
    con = sqlite3.connect(KB_FILE)
    con.executescript("""
        CREATE TABLE brands(base TEXT PRIMARY KEY, shown TEXT, norm TEXT);
        CREATE TABLE generics(norm TEXT PRIMARY KEY, shown TEXT);
        CREATE TABLE interactions(a TEXT, b TEXT, level TEXT, PRIMARY KEY(a, b));
        CREATE TABLE drugs(name TEXT PRIMARY KEY);
    """)
    import_medicines(con)
    import_ddinter(con)
    con.commit()
    con.close()
    print("Done. Now start the server.")