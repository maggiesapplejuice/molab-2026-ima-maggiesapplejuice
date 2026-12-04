"""Sign in with Apple -> our own session token."""
from __future__ import annotations

import hashlib
import secrets
import time
from typing import Optional

import jwt
from fastapi import Depends, Header, HTTPException
from sqlalchemy.orm import Session

from .config import settings
from .db import LoginCode, Place, SessionToken, User, UserSettings, get_session

APPLE_ISSUER = "https://appleid.apple.com"
_jwks = jwt.PyJWKClient(APPLE_ISSUER + "/auth/keys", cache_keys=True)


def verify_apple_identity_token(identity_token: str) -> str:
    """Returns Apple's stable user id ('sub') if the token is genuine and meant for this app."""
    try:
        key = _jwks.get_signing_key_from_jwt(identity_token).key
        claims = jwt.decode(identity_token, key, algorithms=["RS256"], audience=settings.apns_bundle_id,
                            issuer=APPLE_ISSUER)
    except jwt.PyJWTError as e:
        raise HTTPException(401, f"Apple sign-in failed: {e}")
    return claims["sub"]


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def get_or_create_user(db: Session, apple_sub: Optional[str], display_name: str = "") -> User:
    user = db.query(User).filter(User.apple_sub == apple_sub).one_or_none() if apple_sub else None
    if user is None:
        user = User(apple_sub=apple_sub, display_name=display_name)
        user.settings = UserSettings()
        db.add(user)
        db.flush()
        db.add(Place(user_id=user.id, name="Home", is_home=True, keywords=["home"]))
        db.commit()
    return user


def issue_token(db: Session, user: User) -> str:
    token = secrets.token_urlsafe(32)
    db.add(SessionToken(user_id=user.id, token_hash=_hash(token)))
    db.commit()
    return token


def user_for_header(db: Session, authorization: str) -> Optional[User]:
    if not authorization.lower().startswith("bearer "):
        return None
    row = db.query(SessionToken).filter(SessionToken.token_hash == _hash(authorization[7:].strip())).one_or_none()
    return db.get(User, row.user_id) if row else None


def current_user(authorization: str = Header(default=""), db: Session = Depends(get_session)) -> User:
    if not authorization.lower().startswith("bearer "):
        raise HTTPException(401, "Missing bearer token")
    user = user_for_header(db, authorization)
    if user is None:
        raise HTTPException(401, "Invalid token")
    return user


# ---- one-time sign-in codes ------------------------------------------------
CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no 0/O/1/I


def _norm_code(code: str) -> str:
    return "".join(ch for ch in code.upper() if ch in CODE_ALPHABET)


def create_login_code(db: Session, name: str, user_id: Optional[int] = None, hours: int = 24) -> str:
    raw = "".join(secrets.choice(CODE_ALPHABET) for _ in range(8))
    db.add(LoginCode(code_hash=_hash(raw), name=name, user_id=user_id, expires_at=int(time.time()) + hours * 3600))
    db.commit()
    return f"{raw[:4]}-{raw[4:]}"


def redeem_login_code(db: Session, code: str) -> User:
    row = db.query(LoginCode).filter(LoginCode.code_hash == _hash(_norm_code(code))).one_or_none()
    if row is None or row.used_at or row.expires_at < time.time():
        raise HTTPException(401, "That code is wrong or has expired.")
    row.used_at = int(time.time())
    user = db.get(User, row.user_id) if row.user_id else None
    if user is None:
        user = get_or_create_user(db, None, row.name)
        row.user_id = user.id
    db.commit()
    return user
