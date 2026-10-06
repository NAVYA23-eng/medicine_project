import os
import re
import sqlite3
from typing import List, Optional

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel
from rapidfuzz import fuzz, process

KB_FILE = "knowledge.db"
router = APIRouter()

FORM_WORDS = {
    "tablet", "tablets", "tab", "capsule", "capsules", "cap", "caps", "syrup",
    "syp", "syr", "injection", "inj", "cream", "gel", "drops", "drop",
    "suspension", "susp", "ointment", "oint", "lotion", "solution", "powder",
    "sachet", "spray", "inhaler", "respules", "rotacaps", "granules", "liquid",
    "oral", "infusion", "vial", "ampoule", "kit", "shampoo", "soap", "paste",
    "patch", "pen", "nasal", "eye", "ear", "emulsion", "lozenges", "chewable",
    "dispersible", "effervescent", "mouthwash", "gargle", "suppository",
    "cartridge", "neb",
}
UNIT_WORDS = {"mg", "mcg", "ml", "gm", "g", "iu", "w", "v"}
STOP = {
    "take", "after", "before", "food", "meal", "meals", "daily", "morning",
    "night", "evening", "noon", "days", "day", "week", "weeks", "month",
    "months", "with", "water", "once", "twice", "thrice", "times", "time",
    "for", "and", "the", "dr", "doctor", "name", "age", "date", "sex",
    "patient", "hospital", "clinic", "address", "phone", "mobile", "signature",
    "rx", "advice", "review", "follow", "visit", "next", "bp", "weight", "wt",
    "reg", "no", "od", "bd", "bid", "tds", "tid", "qid", "hs", "sos", "stat",
    "iv", "im", "sc", "po", "empty", "stomach", "bedtime", "lunch", "dinner",
    "breakfast",
}
SALTS = {
    "sodium", "potassium", "hydrochloride", "hcl", "maleate", "besylate",
    "besilate", "succinate", "tartrate", "calcium", "magnesium", "sulphate",
    "sulfate", "phosphate", "mesylate", "acetate", "citrate", "fumarate",
    "bromide", "chloride", "nitrate", "dipropionate", "propionate", "axetil",
    "medoxomil", "trihydrate", "dihydrate", "monohydrate", "anhydrous",
    "hydrobromide", "valerate", "bitartrate", "gluconate", "lactate",
    "oxalate", "pamoate", "cilexetil", "pivoxil", "proxetil", "disodium",
    "dihydrochloride",
}
# Indian / British names -> the names used by DDInter
SYNONYMS = {
    "paracetamol": "acetaminophen", "amoxycillin": "amoxicillin",
    "salbutamol": "albuterol", "levosalbutamol": "levalbuterol",
    "frusemide": "furosemide", "glibenclamide": "glyburide",
    "lignocaine": "lidocaine", "rifampicin": "rifampin",
    "adrenaline": "epinephrine", "noradrenaline": "norepinephrine",
    "pethidine": "meperidine", "isoprenaline": "isoproterenol",
    "thyroxine": "levothyroxine", "chlorpheniramine": "chlorphenamine",
    "sulphasalazine": "sulfasalazine", "sulphamethoxazole": "sulfamethoxazole",
    "cefalexin": "cephalexin", "acetylsalicylic acid": "aspirin",
    "oestradiol": "estradiol", "ethinylestradiol": "ethinyl estradiol",
}

PREFIX_RE = re.compile(
    r"^\s*(?:\d+\s*[.)]\s*)?(tab|tablet|tabs|cap|caps|capsule|syp|syr|syrup|"
    r"inj|injection|oint|ointment|drops|drop|susp|suspension|cream|gel|lotion|"
    r"sachet|inhaler|neb)\b\.?\s*", re.I)
FORM_MAP = {"tab": "tablet", "tabs": "tablet", "cap": "capsule", "caps": "capsule",
            "syp": "syrup", "syr": "syrup", "inj": "injection",
            "oint": "ointment", "susp": "suspension", "drop": "drops"}
DOSE_RE = re.compile(r"\b\d+(?:\.\d+)?\s*(?:mg|mcg|g|gm|ml|iu|units?)\b", re.I)
FREQ_RE = re.compile(
    r"\b\d\s*[-–x]\s*\d\s*[-–x]\s*\d\b|\b(?:od|bd|bid|tds|tid|qid|hs|sos|stat)\b",
    re.I)


def norm_generic(s: str) -> str:
    words = [w for w in re.findall(r"[a-z]+", s.lower()) if w not in UNIT_WORDS]
    if not words:
        return ""
    words = [words[0]] + [w for w in words[1:] if w not in SALTS]
    n = " ".join(words)
    return SYNONYMS.get(n, n)


def parse_composition(s: str):
    shown = re.sub(r"\(.*?\)", " ", s)
    shown = " ".join(w for w in re.findall(r"[a-z]+", shown.lower())
                     if w not in UNIT_WORDS)
    return shown, norm_generic(shown)


def parse_line(raw: str):
    text = raw.strip()
    form, prefixed = "", False
    m = PREFIX_RE.match(text)
    if m:
        prefixed = True
        key = m.group(1).lower()
        form = FORM_MAP.get(key, key)
        text = text[m.end():]
    dose_m = DOSE_RE.search(text)
    dose = dose_m.group(0) if dose_m else ""
    cue = prefixed or bool(dose_m) or bool(FREQ_RE.search(text))
    tokens = [w for w in re.findall(r"[a-z]+", text.lower())
              if w not in FORM_WORDS and w not in UNIT_WORDS
              and w not in STOP and len(w) > 1]
    return form, tokens, cue, prefixed, dose


_kb: Optional[dict] = None


def kb() -> dict:
    global _kb
    if _kb is None:
        if not os.path.exists(KB_FILE):
            raise HTTPException(503, "Knowledge base not built. Run: python import_data.py")
        con = sqlite3.connect(KB_FILE)
        brands = {}
        for base, shown, norm in con.execute("SELECT base, shown, norm FROM brands"):
            brands[base] = (shown.split("|") if shown else [],
                            norm.split("|") if norm else [])
        generics = {n: s for n, s in con.execute("SELECT norm, shown FROM generics")}
        con.close()
        _kb = {"brands": brands, "bases": list(brands.keys()), "generics": generics}
    return _kb


def match(tokens: List[str], cue: bool):
    data = kb()
    if not tokens:
        return None
    cands = [tokens[i] + " " + tokens[i + 1] for i in range(len(tokens) - 1)] + tokens
    for c in cands:  # a plain generic name needs no other clue
        n = norm_generic(c)
        if len(n) >= 5 and n in data["generics"]:
            return {"name": c.title(), "shown": [data["generics"][n]],
                    "norm": [n], "score": 100}
    if not cue:
        return None
    for c in cands:  # exact brand name
        if len(c) >= 3 and c in data["brands"]:
            shown, norm = data["brands"][c]
            return {"name": c.title(), "shown": shown, "norm": norm, "score": 100}
    for c in sorted(cands, key=len, reverse=True):  # close spelling (OCR slips)
        if len(c) < 5:
            continue
        r = process.extractOne(c, data["bases"], scorer=fuzz.ratio, score_cutoff=88)
        if r:
            shown, norm = data["brands"][r[0]]
            return {"name": r[0].title(), "shown": shown, "norm": norm,
                    "score": round(r[1])}
    return None


def resolve(name: str):
    _, tokens, _, _, _ = parse_line(name)
    return match(tokens, True)


class IdentifyBody(BaseModel):
    lines: List[str]


class CheckBody(BaseModel):
    new: str
    current: List[str] = []


@router.get("/kb/status")
def status():
    data = kb()
    con = sqlite3.connect(KB_FILE)
    try:
        pairs = con.execute("SELECT COUNT(*) FROM interactions").fetchone()[0]
        drugs = con.execute("SELECT COUNT(*) FROM drugs").fetchone()[0]
    finally:
        con.close()
    return {"brands": len(data["brands"]), "generics": len(data["generics"]),
            "interaction_pairs": pairs, "interaction_drugs": drugs}


@router.post("/identify")
def identify(body: IdentifyBody):
    out, seen = [], set()
    for raw in body.lines[:150]:
        form, tokens, cue, prefixed, dose = parse_line(raw)
        hit = match(tokens, cue)
        if hit:
            key = hit["name"].lower()
            if key in seen:
                continue
            seen.add(key)
            out.append({"raw": raw, "name": hit["name"], "dose": dose, "form": form,
                        "generics": hit["shown"], "matched": True,
                        "score": hit["score"]})
        elif prefixed and tokens:
            out.append({"raw": raw, "name": " ".join(tokens).title(), "dose": dose,
                        "form": form, "generics": [], "matched": False, "score": 0})
    return out


@router.post("/check")
def check(body: CheckBody):
    new = resolve(body.new)
    if new is None:
        return {"found": False, "name": body.new, "generics": [],
                "warnings": [], "unchecked": [], "no_data": []}
    con = sqlite3.connect(KB_FILE)
    warnings, unchecked, no_data = [], [], []
    try:
        for cur_name in body.current[:50]:
            cur = resolve(cur_name)
            if cur is None:
                unchecked.append(cur_name)
                continue
            shared = [new["shown"][i] for i, n in enumerate(new["norm"])
                      if n in cur["norm"]]
            if shared:
                warnings.append({"type": "duplicate", "level": "duplicate",
                                 "with": cur_name, "between": shared})
            for i, a in enumerate(new["norm"]):
                for j, b in enumerate(cur["norm"]):
                    if a == b:
                        continue
                    x, y = sorted((a, b))
                    row = con.execute(
                        "SELECT level FROM interactions WHERE a=? AND b=?",
                        (x, y)).fetchone()
                    if row and row[0] in ("major", "moderate", "minor"):
                        warnings.append({
                            "type": "interaction", "level": row[0],
                            "with": cur_name,
                            "between": [new["shown"][i], cur["shown"][j]]})
        for i, g in enumerate(new["norm"]):
            if not con.execute("SELECT 1 FROM drugs WHERE name=?", (g,)).fetchone():
                no_data.append(new["shown"][i])
    finally:
        con.close()
    order = {"major": 0, "moderate": 1, "duplicate": 2, "minor": 3}
    warnings.sort(key=lambda w: order.get(w["level"], 9))
    return {"found": True, "name": new["name"], "generics": new["shown"],
            "warnings": warnings, "unchecked": unchecked, "no_data": no_data}