"""Request authentication.

Every endpoint derives the caller's identity from a verified Supabase access
token. The user id is never read from the request body or path — that was the
whole hole: any caller could name any user and read their conversations.

Tokens are verified locally against the project's JWKS rather than by calling
`supabase.auth.get_user()`. Two reasons, both learned the hard way:

  * No network round trip on every request.
  * `get_user()` falls back to whatever session the client object is holding, so
    an empty token returns the last-signed-in user instead of raising. Verifying
    the signature ourselves has no such fallback — a token is either validly
    signed or it isn't.

Supabase signs with ES256 on this project (asymmetric, public key published via
JWKS). HS256 is deliberately absent from the allowlist: mixing symmetric and
asymmetric algorithms is how algorithm-confusion attacks get in.
"""

import os
from functools import lru_cache

import jwt
from fastapi import HTTPException, Request
from jwt import PyJWKClient

_ALGORITHMS = ["ES256", "RS256"]
_AUDIENCE = "authenticated"
_UNAUTHENTICATED = {"WWW-Authenticate": "Bearer"}


def _issuer() -> str:
    return os.environ["SUPABASE_URL"].rstrip("/") + "/auth/v1"


@lru_cache
def _jwk_client() -> PyJWKClient:
    """Cached across requests. PyJWKClient keeps its own key cache and refetches
    when it sees an unknown `kid`, so Supabase rotating signing keys doesn't
    need a redeploy."""
    return PyJWKClient(f"{_issuer()}/.well-known/jwks.json")


def _bearer_token(request: Request) -> str:
    scheme, _, token = (request.headers.get("authorization") or "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Missing bearer token", headers=_UNAUTHENTICATED)
    return token.strip()


def current_user_id(request: Request) -> str:
    """FastAPI dependency. Returns the authenticated user's uuid, or raises 401.

    Use as: `def endpoint(user_id: str = Depends(current_user_id))`.
    """
    token = _bearer_token(request)
    try:
        signing_key = _jwk_client().get_signing_key_from_jwt(token).key
        claims = jwt.decode(
            token,
            signing_key,
            algorithms=_ALGORITHMS,
            audience=_AUDIENCE,
            issuer=_issuer(),
            # exp and iat are checked by default; being explicit about requiring
            # them means a token that simply omits exp can't live forever.
            options={"require": ["exp", "sub"]},
        )
    except jwt.ExpiredSignatureError:
        raise HTTPException(401, "Token expired", headers=_UNAUTHENTICATED) from None
    except Exception:
        # Deliberately opaque: which check failed is useful to an attacker and
        # useless to a legitimate client, whose only fix is to sign in again.
        raise HTTPException(401, "Invalid token", headers=_UNAUTHENTICATED) from None

    user_id = claims.get("sub")
    if not user_id:
        raise HTTPException(401, "Invalid token", headers=_UNAUTHENTICATED)
    return user_id
