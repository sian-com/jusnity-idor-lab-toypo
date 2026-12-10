import hashlib
import logging
import os
import re
from typing import NoReturn

import psycopg
from fastapi import Depends, FastAPI, Header, HTTPException, Path, Request
from fastapi.responses import JSONResponse
from psycopg.rows import dict_row

logging.basicConfig(level=logging.INFO, format="%(message)s")
audit_log = logging.getLogger("lab_audit")
error_log = logging.getLogger("lab_member_api")

app = FastAPI(
    title="Lab Member API (Vulnerable Lab)",
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)

DB_DSN = os.environ.get(
    "DATABASE_URL",
    "postgresql://lab_app:lab_app_local_only@db:5432/lab_members_db",
)

# このラボの識別子。scripts/ のスクリプトが /ready の応答の lab と mode を確かめる（同じポートの別のサービスや別ブランチの構成と取り違えないため）
LAB_ID = "lab-member-api"

# 教材用の固定トークン（db/init.sql の見本）だけを受け付ける。形式が違えば 401
TOKEN_RE = re.compile(r"^Bearer ([A-Za-z0-9_-]{16,64})$")

PROFILE_SQL = (
    "SELECT member_id, phone, full_name, full_name_kana, email, "
    "birth_date, gender, address FROM lab_members WHERE member_id = %s"
)
CONTACT_SQL = "SELECT member_id, phone, email, address FROM lab_members WHERE member_id = %s"


@app.exception_handler(Exception)
def unhandled_error(request: Request, exc: Exception):
    # 内部の例外はサーバー側のログにだけ残し、応答には詳細を出さない
    error_log.exception("unhandled error")
    return JSONResponse(
        status_code=500,
        content={"error": "internal_error", "message": "処理中にエラーが発生しました"},
    )


def fetch_one(sql: str, params: tuple):
    with psycopg.connect(DB_DSN, row_factory=dict_row) as conn:
        return conn.execute(sql, params).fetchone()


def reject_unauthenticated() -> NoReturn:
    # 認証できなかった要求も記録する。誰かは分からないので actor は "-"。トークンそのものはログに出さない
    audit_log.info("lab_audit route=auth actor=- target=- decision=deny reason=unauthenticated")
    raise HTTPException(status_code=401, detail="認証が必要です")


def current_member(authorization: str | None = Header(default=None)) -> dict:
    """Authorization ヘッダーのトークンから、ログイン中の会員を求める（認証）。"""
    matched = TOKEN_RE.fullmatch(authorization or "")
    if not matched:
        reject_unauthenticated()
    digest = hashlib.sha256(matched.group(1).encode("utf-8")).hexdigest()
    row = fetch_one(
        "SELECT m.member_id, m.status FROM lab_sessions s "
        "JOIN lab_members m ON m.member_id = s.member_id WHERE s.token_sha256 = %s",
        (digest,),
    )
    if row is None:
        reject_unauthenticated()
    # 穴（運用層）：会員の status を見ていない。停止済み（suspended）の会員のトークンでも通る
    return row


@app.get("/health")
def health():
    return {"status": "ok", "lab": LAB_ID, "mode": "vulnerable"}


@app.get("/ready")
def ready():
    """DB に届き、見本の会員データが入っているときだけ 200 を返す。"""
    try:
        row = fetch_one("SELECT 1 AS ok FROM lab_members LIMIT 1", ())
    except Exception:
        error_log.exception("readiness check failed")
        row = None
    if row is None:
        return JSONResponse(status_code=503, content={"status": "not_ready", "lab": LAB_ID})
    return {"status": "ready", "lab": LAB_ID, "mode": "vulnerable"}


@app.get("/api/v1/me")
def read_me(me: dict = Depends(current_member)):
    """自分の会員情報。取得する相手をトークンの持ち主から決めている（この取得口に穴は無い）。"""
    row = fetch_one(PROFILE_SQL, (me["member_id"],))
    audit_log.info("lab_audit route=me actor=%s target=%s decision=allow", me["member_id"], me["member_id"])
    return row


@app.get("/api/v1/members/{member_id}")
def read_member(member_id: int = Path(..., ge=1), me: dict = Depends(current_member)):
    """
    穴（コード層1）：認証はしているが、member_id がトークンの持ち主本人かを確かめていない。
    ログインしていれば、ほかの会員の ID を指定してその会員の情報を取得できる。
    """
    row = fetch_one(PROFILE_SQL, (member_id,))
    if row is None:
        audit_log.info("lab_audit route=member actor=%s target=%s decision=deny reason=not_found", me["member_id"], member_id)
        raise HTTPException(status_code=404, detail="会員が見つかりません")
    audit_log.info("lab_audit route=member actor=%s target=%s decision=allow", me["member_id"], member_id)
    return row


@app.get("/api/v1/members/{member_id}/contact")
def read_member_contact(
    member_id: int = Path(..., ge=1),
    x_lab_member_id: str | None = Header(default=None),
    me: dict = Depends(current_member),
):
    """
    穴（コード層2）：本人かどうかの確認はあるが、比べる相手が誤っている。
    クライアントが自分で送る X-Lab-Member-Id ヘッダー（申告値）と比べているため、
    ヘッダーを書き換えれば、ほかの会員の連絡先を取得できる。
    """
    if x_lab_member_id != str(member_id):
        audit_log.info("lab_audit route=contact actor=%s target=%s decision=deny", me["member_id"], member_id)
        raise HTTPException(status_code=403, detail="本人の情報だけを取得できます")
    row = fetch_one(CONTACT_SQL, (member_id,))
    if row is None:
        audit_log.info("lab_audit route=contact actor=%s target=%s decision=deny reason=not_found", me["member_id"], member_id)
        raise HTTPException(status_code=404, detail="会員が見つかりません")
    audit_log.info("lab_audit route=contact actor=%s target=%s decision=allow", me["member_id"], member_id)
    return row
