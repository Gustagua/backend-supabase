#!/usr/bin/env python3
"""
test_auth.py — Smoke + concurrency tests for worker-token edge functions.

Tests
-----
1. exchange-worker-token smoke
   Issue a worker token → exchange it → decode the returned JWT → assert claims
   (sub, role, aud, iss, exp TTL ~1h). Optionally verify HS256 signature.

2. issue-worker-token atomicity
   Fire N concurrent POST /issue-worker-token requests for the same user.
   Query public.worker_tokens and assert active count ≤ MAX_ACTIVE_TOKENS_PER_USER.

Prerequisites
-------------
  pip install httpx psycopg2-binary

The debug user (debug@debug.com / debug) must exist in the local Supabase instance.
Run scripts/create-debug-user.ps1 if needed.

Usage
-----
  python scripts/test_auth.py                       # run both tests
  python scripts/test_auth.py --test 1              # smoke only
  python scripts/test_auth.py --test 2              # concurrency only
  python scripts/test_auth.py --concurrency 10      # stress with 10 requests
  python scripts/test_auth.py --url http://localhost:54321 --db postgresql://...
"""

import argparse
import asyncio
import base64
import hashlib
import hmac
import json
import sys
import time
from pathlib import Path
from typing import Optional

import httpx
import psycopg2

# --------------------------------------------------------------------------- #
# Load config from scripts/env.local.json (next to this file)                 #
# --------------------------------------------------------------------------- #

def _load_env_json() -> dict:
    env_path = Path(__file__).parent / "env.local.json"
    if env_path.exists():
        with env_path.open(encoding="utf-8") as f:
            return json.load(f)
    return {}

_ENV = _load_env_json()

def _env(key: str, fallback: str) -> str:
    return _ENV.get(key) or fallback

# --------------------------------------------------------------------------- #
# Config                                                                       #
# --------------------------------------------------------------------------- #

DEFAULT_SUPABASE_URL = _env("SUPABASE_URL_LOCAL", "http://localhost:54321")
DEFAULT_DB_DSN       = _env("SUPABASE_DB_DSN_LOCAL", "postgresql://postgres:postgres@127.0.0.1:54322/postgres")
DEFAULT_JWT_SECRET   = _env("SUPABASE_JWT_SECRET_LOCAL", "super-secret-jwt-token-with-at-least-32-characters-long")

# Matches MAX_ACTIVE_TOKENS_PER_USER in issue-worker-token/index.ts
MAX_ACTIVE_TOKENS = 3

# Default concurrency for test 2 — intentionally > MAX_ACTIVE_TOKENS to
# stress the advisory lock.
DEFAULT_CONCURRENCY = 6

ANON_KEY = _env(
    "SUPABASE_ANON_KEY_LOCAL",
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"
    ".eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9"
    ".CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0",
)

DEBUG_EMAIL = "debug@debug.com"
DEBUG_PASSWORD = "debug"


# --------------------------------------------------------------------------- #
# Output helpers                                                               #
# --------------------------------------------------------------------------- #

GREEN  = "\033[32m"
RED    = "\033[31m"
YELLOW = "\033[33m"
BOLD   = "\033[1m"
RESET  = "\033[0m"


def ok(msg: str) -> None:
    print(f"  {GREEN}[OK]{RESET} {msg}")


def warn(msg: str) -> None:
    print(f"  {YELLOW}[!!]{RESET} {msg}")


def section(title: str) -> None:
    print(f"\n{BOLD}{title}{RESET}")


class TestFailure(Exception):
    pass


def fail(msg: str) -> None:
    print(f"  {RED}[FAIL]{RESET} {msg}")
    raise TestFailure(msg)


def assert_eq(label: str, actual, expected) -> None:
    if actual != expected:
        fail(f"{label}: got {actual!r}, expected {expected!r}")
    ok(f"{label} = {actual!r}")


# --------------------------------------------------------------------------- #
# JWT helpers                                                                  #
# --------------------------------------------------------------------------- #

def _b64url_decode(segment: str) -> bytes:
    segment += "=" * (-len(segment) % 4)
    return base64.urlsafe_b64decode(segment)


def decode_jwt_payload(token: str) -> dict:
    parts = token.split(".")
    if len(parts) != 3:
        raise ValueError(f"Not a JWT: {len(parts)} parts")
    return json.loads(_b64url_decode(parts[1]))


def verify_jwt_hs256(token: str, secret: str) -> bool:
    parts = token.split(".")
    if len(parts) != 3:
        return False
    signing_input = f"{parts[0]}.{parts[1]}".encode()
    expected_sig = _b64url_decode(parts[2])
    computed_sig = hmac.new(secret.encode(), signing_input, hashlib.sha256).digest()
    return hmac.compare_digest(expected_sig, computed_sig)


# --------------------------------------------------------------------------- #
# Setup: authenticate the debug user                                           #
# --------------------------------------------------------------------------- #

def sign_in(base_url: str) -> tuple[str, str]:
    """Returns (access_token, user_id). Raises TestFailure on auth error."""
    resp = httpx.post(
        f"{base_url}/auth/v1/token?grant_type=password",
        headers={"apikey": ANON_KEY, "Content-Type": "application/json"},
        json={"email": DEBUG_EMAIL, "password": DEBUG_PASSWORD},
        timeout=15,
    )
    if resp.status_code != 200:
        raise TestFailure(
            f"signInWithPassword failed: HTTP {resp.status_code}\n"
            f"  Hint: run scripts/create-debug-user.ps1\n"
            f"  Body: {resp.text[:200]}"
        )
    data = resp.json()
    return data["access_token"], data["user"]["id"]


# --------------------------------------------------------------------------- #
# Test 1: exchange-worker-token smoke                                          #
# --------------------------------------------------------------------------- #

def test_exchange_smoke(base_url: str, user_jwt: str, user_id: str, jwt_secret: str) -> None:
    section("Test 1: exchange-worker-token smoke")

    # — issue
    print("  Issuing worker token (POST /issue-worker-token)...")
    r = httpx.post(
        f"{base_url}/functions/v1/issue-worker-token",
        headers={
            "apikey": ANON_KEY,
            "Authorization": f"Bearer {user_jwt}",
            "Content-Type": "application/json",
        },
        json={"device_label": "pytest-smoke"},
        timeout=20,
    )
    if r.status_code not in (200, 201):
        fail(f"HTTP {r.status_code}: {r.text[:300]}")

    issue_data = r.json()
    worker_token = issue_data.get("workerToken", "")
    if not worker_token:
        fail("Response body has no 'workerToken'")
    token_id = issue_data.get("tokenId", "?")
    ok(f"Worker token issued (tokenId={token_id[:8]}...)")

    # — exchange
    print("  Exchanging for access token (POST /exchange-worker-token)...")
    r2 = httpx.post(
        f"{base_url}/functions/v1/exchange-worker-token",
        headers={"apikey": ANON_KEY, "Content-Type": "application/json"},
        json={"workerToken": worker_token},
        timeout=20,
    )
    if r2.status_code != 200:
        fail(f"HTTP {r2.status_code}: {r2.text[:300]}")

    exchange_data = r2.json()
    access_token = exchange_data.get("accessToken", "")
    if not access_token:
        fail("Response body has no 'accessToken'")
    ok("Access token received")

    # — decode and assert standard claims
    payload = decode_jwt_payload(access_token)
    now = int(time.time())

    assert_eq("sub", payload.get("sub"), user_id)
    assert_eq("role", payload.get("role"), "authenticated")
    assert_eq("aud", payload.get("aud"), "authenticated")
    assert_eq("is_anonymous", payload.get("is_anonymous"), False)

    iss = payload.get("iss", "")
    if "/auth/v1" not in iss:
        fail(f"iss '{iss}' does not contain '/auth/v1'")
    ok(f"iss contains '/auth/v1': {iss}")

    exp_in = payload.get("exp", 0) - now
    if not (3400 <= exp_in <= 3700):
        fail(f"exp TTL = {exp_in}s — expected ~3600s")
    ok(f"exp TTL = {exp_in}s (~{exp_in // 60} min)")

    amr = payload.get("amr", [])
    if not any(entry.get("method") == "worker_token" for entry in amr):
        fail(f"amr does not contain method='worker_token': {amr}")
    ok("amr method = 'worker_token'")

    # — verify HS256 signature (best-effort: wrong secret → warn, not fail)
    if verify_jwt_hs256(access_token, jwt_secret):
        ok("HS256 signature valid")
    else:
        warn(
            "Signature mismatch — if --jwt-secret is wrong this is expected. "
            "Run: supabase status | grep 'JWT Secret'"
        )

    # — cross-check userId in response body
    returned_uid = exchange_data.get("userId", "")
    assert_eq("userId (response body)", returned_uid, user_id)

    print()
    ok(f"{BOLD}Test 1 PASSED{RESET}")


# --------------------------------------------------------------------------- #
# Test 2: concurrent issue-worker-token                                        #
# --------------------------------------------------------------------------- #

async def _issue_once(
    client: httpx.AsyncClient,
    base_url: str,
    user_jwt: str,
    idx: int,
) -> Optional[dict]:
    try:
        resp = await client.post(
            f"{base_url}/functions/v1/issue-worker-token",
            headers={
                "apikey": ANON_KEY,
                "Authorization": f"Bearer {user_jwt}",
                "Content-Type": "application/json",
            },
            json={"device_label": f"pytest-conc-{idx}"},
            timeout=30,
        )
        if resp.status_code in (200, 201):
            return resp.json()
        print(f"    [{idx}] HTTP {resp.status_code} — {resp.text[:80]}")
        return None
    except Exception as exc:
        print(f"    [{idx}] error: {exc}")
        return None


async def _gather_issues(base_url: str, user_jwt: str, n: int) -> list[dict]:
    async with httpx.AsyncClient() as client:
        results = await asyncio.gather(
            *[_issue_once(client, base_url, user_jwt, i) for i in range(n)]
        )
    return [r for r in results if r is not None]


def test_concurrency(
    base_url: str,
    db_dsn: str,
    user_jwt: str,
    user_id: str,
    concurrency: int,
) -> None:
    section(
        f"Test 2: issue-worker-token atomicity "
        f"({concurrency} concurrent requests, MAX_ACTIVE={MAX_ACTIVE_TOKENS})"
    )

    print(f"  Firing {concurrency} simultaneous requests for user {user_id[:8]}…")
    results = asyncio.run(_gather_issues(base_url, user_jwt, concurrency))
    ok(f"{len(results)}/{concurrency} requests returned 2xx")

    if len(results) == 0:
        fail("All requests failed — edge function unreachable or returning errors")

    # — query DB
    print("  Querying public.worker_tokens (psycopg2)…")
    try:
        conn = psycopg2.connect(db_dsn)
    except psycopg2.OperationalError as exc:
        fail(f"Cannot connect to DB ({db_dsn}): {exc}")

    try:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT COUNT(*) FROM public.worker_tokens "
                "WHERE user_id = %s AND revoked_at IS NULL",
                (user_id,),
            )
            active_count: int = cur.fetchone()[0]
    finally:
        conn.close()

    print(f"  Active tokens for user: {active_count}")

    if active_count > MAX_ACTIVE_TOKENS:
        fail(
            f"Invariant violated: {active_count} active tokens > MAX_ACTIVE_TOKENS "
            f"({MAX_ACTIVE_TOKENS}). The pg_advisory_xact_lock did NOT prevent the race."
        )
    ok(f"Active count {active_count} <= {MAX_ACTIVE_TOKENS} (MAX) -- advisory lock held")

    # — also sanity-check token_ids in responses are unique
    token_ids = [r.get("tokenId") for r in results if r.get("tokenId")]
    if len(token_ids) != len(set(token_ids)):
        fail(f"Duplicate tokenIds in responses: {token_ids}")
    ok(f"All {len(token_ids)} returned tokenIds are unique")

    print()
    ok(f"{BOLD}Test 2 PASSED{RESET}")


# --------------------------------------------------------------------------- #
# Entry point                                                                  #
# --------------------------------------------------------------------------- #

def main() -> None:
    parser = argparse.ArgumentParser(
        description="Worker token edge function tests (local Supabase)",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument(
        "--url", default=DEFAULT_SUPABASE_URL,
        help=f"Supabase base URL (default: {DEFAULT_SUPABASE_URL})",
    )
    parser.add_argument(
        "--db", default=DEFAULT_DB_DSN,
        help="PostgreSQL DSN for direct DB queries in test 2",
    )
    parser.add_argument(
        "--jwt-secret", default=DEFAULT_JWT_SECRET,
        help="SUPABASE_JWT_SECRET for HS256 signature check in test 1",
    )
    parser.add_argument(
        "--concurrency", type=int, default=DEFAULT_CONCURRENCY,
        help=f"Concurrent requests for test 2 (default: {DEFAULT_CONCURRENCY})",
    )
    parser.add_argument(
        "--test", choices=["1", "2", "all"], default="all",
        help="Which test(s) to run (default: all)",
    )
    args = parser.parse_args()

    print(f"\n{BOLD}Worker Token Tests{RESET} — {args.url}")
    print("=" * 60)

    # Setup: authenticate
    section("Setup: authenticate debug user")
    try:
        user_jwt, user_id = sign_in(args.url)
    except TestFailure as exc:
        print(f"\n{RED}Setup failed:{RESET} {exc}")
        sys.exit(1)
    ok(f"Signed in as {DEBUG_EMAIL} (user_id={user_id[:8]}…)")

    failures: list[str] = []

    if args.test in ("1", "all"):
        try:
            test_exchange_smoke(args.url, user_jwt, user_id, args.jwt_secret)
        except TestFailure as exc:
            failures.append(f"Test 1: {exc}")

    if args.test in ("2", "all"):
        try:
            test_concurrency(args.url, args.db, user_jwt, user_id, args.concurrency)
        except TestFailure as exc:
            failures.append(f"Test 2: {exc}")

    print("\n" + "=" * 60)
    if failures:
        print(f"\n{RED}{BOLD}FAILED ({len(failures)} failure(s)):{RESET}")
        for f in failures:
            print(f"  - {f}")
        sys.exit(1)
    else:
        print(f"\n{GREEN}{BOLD}All tests passed.{RESET}\n")


if __name__ == "__main__":
    main()
