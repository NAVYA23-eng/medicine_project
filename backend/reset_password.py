import sqlite3
import sys

from main import DB_FILE, hash_pw

con = sqlite3.connect(DB_FILE)
if len(sys.argv) == 1 or sys.argv[1] == "list":
    for row in con.execute("SELECT id, username, role FROM users"):
        print(row)
elif len(sys.argv) == 4 and sys.argv[1] == "reset":
    username, new = sys.argv[2].strip().lower(), sys.argv[3]
    cur = con.execute("UPDATE users SET password_hash=? WHERE username=?",
                      (hash_pw(new), username))
    con.commit()
    print("Password changed" if cur.rowcount else "No such user")
else:
    print("Usage: python reset_password.py list")
    print("       python reset_password.py reset <username> <newpassword>")