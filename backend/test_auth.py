"""End-to-end check that identity is enforced, not merely requested.

Creates two throwaway Supabase users, then asserts that every data endpoint is
unreachable without a valid token and returns only the caller's own data with
one. Deletes the users afterwards, whatever happens.

Run from backend/:  python test_auth.py
Costs nothing — it deliberately avoids the endpoints that call a model.
"""

import os
import sys
import uuid

from dotenv import load_dotenv

load_dotenv("../.env")

import jwt
from fastapi.testclient import TestClient
from supabase import create_client

from app import app

URL = os.environ["SUPABASE_URL"]
SERVICE_KEY = os.environ["SUPABASE_SERVICE_KEY"]
PASSWORD = "Test-passw0rd!23"

results = []


def check(name: str, ok: bool, detail: str = "") -> None:
    results.append((name, ok, detail))
    print(f"  {'PASS' if ok else 'FAIL'}  {name}" + (f"  [{detail}]" if detail and not ok else ""))


def make_user(admin, label: str) -> tuple[str, str]:
    """Returns (user_id, access_token). Signs in on a throwaway client because
    sign_in_with_password mutates the client's auth state — do it on the admin
    client and it stops being service-role, which then breaks cleanup."""
    email = f"tethr-authtest-{label}-{uuid.uuid4().hex[:8]}@example.com"
    user_id = admin.auth.admin.create_user(
        {"email": email, "password": PASSWORD, "email_confirm": True}
    ).user.id
    signer = create_client(URL, SERVICE_KEY)
    token = signer.auth.sign_in_with_password({"email": email, "password": PASSWORD}).session.access_token
    return user_id, token


def main() -> int:
    admin = create_client(URL, SERVICE_KEY)
    client = TestClient(app)
    created: list[str] = []

    try:
        a_id, a_token = make_user(admin, "a")
        created.append(a_id)
        b_id, b_token = make_user(admin, "b")
        created.append(b_id)
        print(f"\ntest users: A={a_id[:8]}… B={b_id[:8]}…\n")

        A = {"Authorization": f"Bearer {a_token}"}
        B = {"Authorization": f"Bearer {b_token}"}

        print("unauthenticated access is refused")
        for method, path in [
            ("GET", "/conversation"), ("GET", "/memory"),
            ("POST", "/chat"), ("POST", "/voice/session"),
            ("POST", "/voice/transcript"), ("POST", "/voice/tool"),
            ("POST", "/voice/session/end"), ("POST", "/memory/reflect"),
        ]:
            r = client.request(method, path, json={})
            check(f"{method} {path} without a token -> 401", r.status_code == 401, str(r.status_code))

        print("\nmalformed and forged tokens are refused")
        forged = jwt.encode(
            {"sub": b_id, "aud": "authenticated", "iss": URL.rstrip("/") + "/auth/v1", "exp": 1 << 31},
            "not-the-signing-key",
            algorithm="HS256",
        )
        for label, header in [
            ("garbage token", {"Authorization": "Bearer not.a.jwt"}),
            ("empty bearer", {"Authorization": "Bearer "}),
            ("wrong scheme", {"Authorization": a_token}),
            ("truncated signature", {"Authorization": f"Bearer {a_token[:-6]}aaaaaa"}),
            ("HS256 forged, claims another user", {"Authorization": f"Bearer {forged}"}),
        ]:
            r = client.get("/conversation", headers=header)
            check(f"{label} -> 401", r.status_code == 401, str(r.status_code))

        print("\na valid token works and sees only its own data")
        r = client.get("/conversation", headers=A)
        check("GET /conversation with A's token -> 200", r.status_code == 200, r.text[:80])

        # Seed one memory for A only, through the service role, then prove B
        # cannot see it. user_id is no longer a parameter anywhere, so this is
        # really asserting that nothing else lets a caller choose an identity.
        marker = f"AUTHTEST-{uuid.uuid4().hex[:6]}"
        admin.table("profiles").insert({"id": a_id}).execute()
        admin.table("memories").insert({"user_id": a_id, "content": marker}).execute()

        ra = client.get("/memory", headers=A)
        rb = client.get("/memory", headers=B)
        check("A sees own memory", ra.status_code == 200 and marker in ra.text, ra.text[:80])
        check("B cannot see A's memory", rb.status_code == 200 and marker not in rb.text, rb.text[:80])

        print("\nidentity cannot be overridden by the request body")
        r = client.post("/voice/transcript", headers=B,
                        json={"role": "user", "content": marker + "-FROM-B", "user_id": a_id})
        check("stray user_id in body is ignored -> 200", r.status_code == 200, r.text[:80])
        ra2 = client.get("/memory", headers=A)
        rconv_a = client.get("/conversation", headers=A)
        check("B's message did not land in A's history",
              marker + "-FROM-B" not in rconv_a.text, "leaked!")

        print("\nunauthenticated endpoints still work")
        check("GET /health -> 200", client.get("/health").status_code == 200)
        cfg = client.get("/config")
        check("GET /config -> 200", cfg.status_code == 200)
        check("/config does not leak the service key",
              SERVICE_KEY not in cfg.text, "SERVICE KEY EXPOSED")

    finally:
        for uid in created:
            try:
                create_client(URL, SERVICE_KEY).auth.admin.delete_user(uid)
            except Exception as exc:
                print(f"  cleanup warning: could not delete {uid}: {exc}")
        print("\ncleaned up test users")

    failed = [r for r in results if not r[1]]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
