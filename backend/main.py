import difflib
import hashlib
import hmac
import os
import sqlite3
import time
from datetime import datetime
from typing import Optional
from knowledge import router as knowledge_router
import jwt
from fastapi import Depends, FastAPI, HTTPException
from fastapi.security import OAuth2PasswordBearer, OAuth2PasswordRequestForm
from pydantic import BaseModel

# Change this secret before using the server for real.
SECRET = os.environ.get("MED_SECRET", "change-this-secret-before-real-use")
TOKEN_HOURS = 12
ROLES = {"patient", "caregiver", "doctor"}
DB_FILE = "server.db"

# Starter list for validation. Add more names, or connect a real drug database later.
KNOWN = {
    "paracetamol", "ibuprofen", "diclofenac", "aspirin", "amoxicillin",
    "azithromycin", "ciprofloxacin", "cefixime", "metronidazole", "metformin",
    "glimepiride", "atorvastatin", "rosuvastatin", "amlodipine", "telmisartan",
    "losartan", "atenolol", "metoprolol", "clopidogrel", "pantoprazole",
    "omeprazole", "domperidone", "ondansetron", "cetirizine", "levocetirizine",
    "montelukast", "salbutamol", "prednisolone", "levothyroxine", "gabapentin",
    "vitamin", "calcium", "folic", "dolo", "crocin", "combiflam",
}

app = FastAPI(title="Medicine Reminder API")
app.include_router(knowledge_router)
oauth = OAuth2PasswordBearer(tokenUrl="login")


# ---------- database ----------
def init_db():
    con = sqlite3.connect(DB_FILE)
    con.executescript("""
    CREATE TABLE IF NOT EXISTS users(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT UNIQUE NOT NULL,
        password_hash TEXT NOT NULL,
        role TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS medicines(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_id INTEGER NOT NULL, name TEXT NOT NULL,
        hour INTEGER NOT NULL, minute INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS doses(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_id INTEGER NOT NULL, med_name TEXT NOT NULL, taken_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS links(
        patient_id INTEGER NOT NULL, viewer_id INTEGER NOT NULL,
        PRIMARY KEY(patient_id, viewer_id));
    CREATE TABLE IF NOT EXISTS alerts(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL, med_name TEXT NOT NULL,
        created_at TEXT NOT NULL, seen INTEGER NOT NULL DEFAULT 0);
    """)
    con.commit()
    con.close()


init_db()


def run(sql, args=(), fetch=False):
    con = sqlite3.connect(DB_FILE)
    con.row_factory = sqlite3.Row
    try:
        cur = con.execute(sql, args)
        rows = [dict(r) for r in cur.fetchall()] if fetch else None
        con.commit()
        return rows if fetch else cur.lastrowid
    finally:
        con.close()


# ---------- passwords and tokens ----------
def hash_pw(pw: str) -> str:
    salt = os.urandom(16)
    h = hashlib.pbkdf2_hmac("sha256", pw.encode(), salt, 200_000)
    return salt.hex() + "$" + h.hex()


def check_pw(pw: str, stored: str) -> bool:
    salt_hex, h_hex = stored.split("$")
    h = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(salt_hex), 200_000)
    return hmac.compare_digest(h.hex(), h_hex)


def make_token(user: dict) -> str:
    payload = {
        "sub": str(user["id"]),
        "role": user["role"],
        "exp": int(time.time()) + TOKEN_HOURS * 3600,
    }
    return jwt.encode(payload, SECRET, algorithm="HS256")


def current_user(token: str = Depends(oauth)):
    try:
        data = jwt.decode(token, SECRET, algorithms=["HS256"])
    except jwt.PyJWTError:
        raise HTTPException(401, "Invalid or expired token")
    rows = run("SELECT id, username, role FROM users WHERE id=?",
               (int(data["sub"]),), fetch=True)
    if not rows:
        raise HTTPException(401, "User not found")
    return rows[0]


def need(*roles):
    """Role-based access control: allow only the listed roles."""
    def check(user=Depends(current_user)):
        if user["role"] not in roles:
            raise HTTPException(403, "Your role is not allowed to do this")
        return user
    return check


def check_access(viewer: dict, patient_id: int):
    ok = run("SELECT 1 FROM links WHERE patient_id=? AND viewer_id=?",
             (patient_id, viewer["id"]), fetch=True)
    if not ok:
        raise HTTPException(403, "This patient has not shared data with you")


# ---------- request shapes ----------
class Register(BaseModel):
    username: str
    password: str
    role: str = "patient"


class Med(BaseModel):
    name: str
    hour: int
    minute: int


class Dose(BaseModel):
    med_name: str
    taken_at: Optional[str] = None


class Link(BaseModel):
    username: str


# ---------- accounts ----------
@app.post("/register")
def register(body: Register):
    username = body.username.strip().lower()
    if not username:
        raise HTTPException(400, "Username is required")
    if body.role not in ROLES:
        raise HTTPException(400, "Role must be patient, caregiver or doctor")
    if len(body.password) < 6:
        raise HTTPException(400, "Password must be at least 6 characters")
    try:
        uid = run("INSERT INTO users(username, password_hash, role) VALUES(?,?,?)",
                  (username, hash_pw(body.password), body.role))
    except sqlite3.IntegrityError:
        raise HTTPException(409, "Username already taken")
    return {"id": uid, "username": username, "role": body.role}


@app.post("/login")
def login(form: OAuth2PasswordRequestForm = Depends()):
    name = form.username.strip().lower()
    rows = run("SELECT * FROM users WHERE username=?", (name,), fetch=True)
    if not rows:
        print(f"LOGIN FAILED: no user named '{name}'")
        raise HTTPException(401, "Wrong username or password")
    if not check_pw(form.password, rows[0]["password_hash"]):
        print(f"LOGIN FAILED: wrong password for '{name}' (typed password length: {len(form.password)})")
        raise HTTPException(401, "Wrong username or password")
    return {"access_token": make_token(rows[0]), "token_type": "bearer",
            "role": rows[0]["role"]}


# ---------- patient: medicines and history ----------
@app.get("/medicines")
def list_meds(user=Depends(need("patient"))):
    return run("SELECT id, name, hour, minute FROM medicines WHERE owner_id=?",
               (user["id"],), fetch=True)


@app.post("/medicines")
def add_med(m: Med, user=Depends(need("patient"))):
    if not (0 <= m.hour <= 23 and 0 <= m.minute <= 59):
        raise HTTPException(400, "Invalid time")
    mid = run("INSERT INTO medicines(owner_id, name, hour, minute) VALUES(?,?,?,?)",
              (user["id"], m.name.strip(), m.hour, m.minute))
    return {"id": mid, **m.model_dump()}


@app.delete("/medicines/{med_id}")
def delete_med(med_id: int, user=Depends(need("patient"))):
    run("DELETE FROM medicines WHERE id=? AND owner_id=?", (med_id, user["id"]))
    return {"deleted": med_id}


@app.post("/doses")
def add_dose(d: Dose, user=Depends(need("patient"))):
    when = d.taken_at or datetime.now().isoformat()
    run("INSERT INTO doses(owner_id, med_name, taken_at) VALUES(?,?,?)",
        (user["id"], d.med_name.strip(), when))
    return {"saved": True}


@app.get("/doses")
def my_doses(user=Depends(need("patient"))):
    return run("SELECT med_name, taken_at FROM doses WHERE owner_id=? ORDER BY id DESC",
               (user["id"],), fetch=True)


# ---------- patient shares data with a caregiver or doctor ----------
@app.post("/links")
def link(body: Link, user=Depends(need("patient"))):
    rows = run("SELECT id, role FROM users WHERE username=?",
               (body.username.strip().lower(),), fetch=True)
    if not rows or rows[0]["role"] not in ("caregiver", "doctor"):
        raise HTTPException(404, "No caregiver or doctor with that username")
    run("INSERT OR IGNORE INTO links(patient_id, viewer_id) VALUES(?,?)",
        (user["id"], rows[0]["id"]))
    return {"linked": body.username}


# ---------- caregiver / doctor ----------
@app.get("/patients")
def my_patients(user=Depends(need("caregiver", "doctor"))):
    return run("""SELECT u.id, u.username FROM links l
                  JOIN users u ON u.id = l.patient_id
                  WHERE l.viewer_id=?""", (user["id"],), fetch=True)


@app.get("/patients/{patient_id}/medicines")
def patient_meds(patient_id: int, user=Depends(need("caregiver", "doctor"))):
    check_access(user, patient_id)
    return run("SELECT name, hour, minute FROM medicines WHERE owner_id=?",
               (patient_id,), fetch=True)


@app.get("/patients/{patient_id}/doses")
def patient_doses(patient_id: int, user=Depends(need("caregiver", "doctor"))):
    check_access(user, patient_id)
    return run("SELECT med_name, taken_at FROM doses WHERE owner_id=? ORDER BY id DESC",
               (patient_id,), fetch=True)


# ---------- escalation ----------
@app.post("/missed")
def missed(d: Dose, user=Depends(need("patient"))):
    run("INSERT INTO alerts(patient_id, med_name, created_at, seen) VALUES(?,?,?,0)",
        (user["id"], d.med_name.strip(), datetime.now().isoformat()))
    return {"alert": "sent to linked caregivers and doctors"}


@app.get("/alerts")
def alerts(user=Depends(need("caregiver", "doctor"))):
    return run("""SELECT a.id, u.username AS patient, a.med_name, a.created_at
                  FROM alerts a
                  JOIN links l ON l.patient_id = a.patient_id
                  JOIN users u ON u.id = a.patient_id
                  WHERE l.viewer_id=? AND a.seen=0
                  ORDER BY a.id DESC""", (user["id"],), fetch=True)


@app.post("/alerts/{alert_id}/seen")
def alert_seen(alert_id: int, user=Depends(need("caregiver", "doctor"))):
    run("""UPDATE alerts SET seen=1 WHERE id=? AND patient_id IN
           (SELECT patient_id FROM links WHERE viewer_id=?)""",
        (alert_id, user["id"]))
    return {"seen": alert_id}


# ---------- medicine validation ----------
@app.get("/validate")
def validate(name: str, user=Depends(current_user)):
    parts = name.strip().lower().split()
    word = parts[0] if parts else ""
    if word in KNOWN:
        return {"valid": True, "match": word}
    return {"valid": False,
            "suggestions": difflib.get_close_matches(word, KNOWN, n=3, cutoff=0.75)}