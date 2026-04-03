"""Quick cleanup + verify script - minimal, no imports from project."""
import os, sys
os.chdir(os.path.dirname(os.path.abspath(__file__)))
from dotenv import load_dotenv
load_dotenv()

from supabase import create_client

url = os.getenv("GUSTAGUA_SUPABASE_URL")
key = os.getenv("GUSTAGUA_SUPABASE_KEY")
client = create_client(url, key)

USER_EMAIL = "crisleonelo@gmail.com"
SINCE = "2026-03-17T00:00:00"

print("[1] Finding user...")
users_raw = client.auth.admin.list_users()
users = getattr(users_raw, 'users', users_raw)
user_id = None
for u in (users if isinstance(users, list) else []):
    e = getattr(u, 'email', None)
    i = getattr(u, 'id', None)
    if e and e.lower() == USER_EMAIL:
        user_id = i
        print(f"    Found: {e} -> {i}")
        break

if not user_id:
    print("    NOT FOUND - exiting")
    sys.exit(1)

print("[2] Deleting ingresos...")
ingresos = client.schema("pileteria").table("ingresos").select("id").eq("piletero_id", user_id).gte("created_at", SINCE).execute()
for row in (ingresos.data or []):
    client.schema("pileteria").table("ingresos").delete().eq("id", row["id"]).execute()
    print(f"    Deleted ingreso {row['id']}")

print("[3] Deleting notification preferences...")
try:
    prefs = client.schema("notifications").table("user_preferences").select("user_id").eq("user_id", user_id).execute()
    if prefs.data:
        client.schema("notifications").table("user_preferences").delete().eq("user_id", user_id).execute()
        print(f"    Deleted {len(prefs.data)} preference(s)")
    else:
        print("    No preferences found")
except Exception as ex:
    print(f"    Error: {ex}")

print("[DONE] Cleanup complete")
