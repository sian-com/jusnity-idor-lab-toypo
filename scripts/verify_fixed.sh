#!/usr/bin/env bash
# solution（修正済みの構成）で、4つの層の修正が1つずつ効いていることを確かめる。
# 送り先は 127.0.0.1 だけ。1件でも期待と違えば終了コード 1 で止まる。
#
# 回数の制限（1つのトークンにつき毎秒5回・上乗せ10回）に検査そのものが当たらないよう、
# [7a] の前に会員1のトークンで出す要求は8回にしてある。検査を足すときはこの回数に気を付ける。
set -euo pipefail

cd "$(dirname "$0")/.."

PORT="${LAB_GATEWAY_PORT:-18140}"
BASE="http://127.0.0.1:${PORT}"

# 教材用の固定トークン（db/init.sql の見本。実在の認証情報ではない）
TOKEN_M01="labtok-m01-4f9a1c7e2b6d"
TOKEN_M02="labtok-m02-8d3e5a0c9f17"
TOKEN_M03="labtok-m03-b62c7d41e0a9"
TOKEN_M12="labtok-m12-0e7b3f95c2d8"

TMP_BODY="$(mktemp)"
TMP_LIST="$(mktemp)"
trap 'rm -f "$TMP_BODY" "$TMP_LIST"' EXIT

echo "=== [0] Readiness check (${BASE}/ready) ==="
READY_OK=0
for i in $(seq 1 30); do
  CODE="$(curl -s --max-time 5 -o "$TMP_BODY" -w '%{http_code}' "${BASE}/ready" || true)"
  if [ "$CODE" = "200" ]; then
    READY_OK=1
    break
  fi
  sleep 1
done
if [ "$READY_OK" != "1" ]; then
  echo "ERROR: API/DB readiness check failed on port ${PORT}" >&2
  exit 1
fi
# 同じポートで別のサービスや main の構成が動いていないかを、/ready の lab と mode で確かめる。
# 中身の検査は python3 -I（PYTHON* の環境変数を読まない）で、assert を使わずに行う。
python3 -I - "$TMP_BODY" <<'PY'
import json, sys
try:
    data = json.loads(open(sys.argv[1], encoding="utf-8").read())
except ValueError:
    data = None
if not isinstance(data, dict) or data.get("lab") != "lab-member-api":
    print(f"ERROR: the port answers, but it is not this lab (/ready returned {data!r})", file=sys.stderr)
    sys.exit(1)
if data.get("mode") != "fixed":
    print(f"ERROR: /ready reports mode={data.get('mode')!r}, expected 'fixed'. "
          "Another branch's stack may still be running: run docker compose down -v on that branch first.", file=sys.stderr)
    sys.exit(1)
PY
echo "READY: HTTP 200"
echo ""

# [8] で「この実行で出たログ」だけを見るため、いまのログの行数を控えておく（前の実行のログで合格させない）
AUDIT_BASE_LINES="$(docker compose logs --no-color api 2>/dev/null | wc -l | tr -d ' ' || true)"
AUDIT_BASE_LINES="${AUDIT_BASE_LINES:-0}"
# 実行ごとに変わる、存在しない会員 ID（[8] でこの ID への拒否の記録を探す）
RUN_TARGET_ID="$(( ((RANDOM << 15) | RANDOM) + 100000 ))"

# assert_case <見出し> <期待するHTTP状態> <中身の確かめ方> <パス> [curl に足す引数...]
assert_case() {
  local label="$1"
  local expected_code="$2"
  local py_check="$3"
  local path="$4"
  shift 4

  local got_code
  got_code="$(curl -sS -o "$TMP_BODY" -w '%{http_code}' "$@" "${BASE}${path}")"
  echo "=== ${label} ==="
  cat "$TMP_BODY"
  echo ""
  echo "HTTP_STATUS:${got_code}"
  if [ "$got_code" != "$expected_code" ]; then
    echo "FAIL (${label}): expected HTTP ${expected_code}, got ${got_code}" >&2
    exit 1
  fi
  python3 -I - "$TMP_BODY" "$py_check" <<'PY'
import json, sys

def check(cond, detail):
    # PYTHONOPTIMIZE で消えないよう、assert ではなく明示的に終了コード 1 で止める
    if not cond:
        print(f"FAIL (body): {detail}", file=sys.stderr)
        sys.exit(1)

raw = open(sys.argv[1], encoding="utf-8").read()
try:
    data = json.loads(raw)
except ValueError:
    check(False, f"response is not JSON: {raw[:200]!r}")
mode = sys.argv[2]
# ほかの会員（会員2・会員12）の値が応答に混ざっていないこと
OTHERS = ["佐藤 花子", "090-0000-0002", "member02@example.com", "見本 停止", "090-0000-0012", "member12@example.com"]
if mode == "me_1":
    check(isinstance(data, dict) and data.get("member_id") == 1 and data.get("full_name") == "山田 太郎"
          and data.get("phone") == "090-0000-0001", data)
    check(not any(v in raw for v in OTHERS), raw)
elif mode == "contact_1":
    check(data == {
        "member_id": 1,
        "phone": "090-0000-0001",
        "email": "member01@example.com",
        "address": "東京都サンプル区1-1-1",
    }, data)
elif mode == "unauthenticated":
    check(data == {"detail": "認証が必要です"}, data)
elif mode == "not_self":
    check(data == {"detail": "本人の情報だけを取得できます"}, data)
    check(not any(v in raw for v in OTHERS), raw)
elif mode == "suspended":
    check(data == {"detail": "このアカウントは停止されています"}, data)
    check(not any(v in raw for v in OTHERS), raw)
else:
    check(False, f"unknown mode: {mode}")
PY
  echo ""
}

assert_case "[1] 正常：会員1のトークンで自分の情報（/api/v1/me）を取得 -> 200" \
  "200" "me_1" "/api/v1/me" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[2a] 正常：会員1のトークンで自分の ID を指定 -> 200" \
  "200" "me_1" "/api/v1/members/1" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[2b] 正常：会員1のトークンで自分の連絡先を取得 -> 200" \
  "200" "contact_1" "/api/v1/members/1/contact" \
  -H "Authorization: Bearer ${TOKEN_M01}" -H "X-Lab-Member-Id: 1"

assert_case "[3] 認証なしで会員2の情報を要求 -> 401" \
  "401" "unauthenticated" "/api/v1/members/2"

assert_case "[4a] コード層1（authz）：会員1のトークンで会員2の ID を指定 -> 403" \
  "403" "not_self" "/api/v1/members/2" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[4b] コード層1（authz）：会員1のトークンで会員12の ID を指定 -> 403" \
  "403" "not_self" "/api/v1/members/12" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[4c] コード層1（authz）：存在しない ID（999）でも同じ 403（ID があるかどうかを応答から区別できない）" \
  "403" "not_self" "/api/v1/members/999" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[5a] コード層2（trust）：X-Lab-Member-Id を 2 に書き換えて会員2の連絡先を要求 -> 403" \
  "403" "not_self" "/api/v1/members/2/contact" \
  -H "Authorization: Bearer ${TOKEN_M01}" -H "X-Lab-Member-Id: 2"

assert_case "[5b] コード層2（trust）：X-Lab-Member-Id を送らなくても自分の連絡先は取得できる（申告値に頼っていない） -> 200" \
  "200" "contact_1" "/api/v1/members/1/contact" \
  -H "Authorization: Bearer ${TOKEN_M01}"

assert_case "[6a] 運用層（suspend）：停止済みの会員12のトークンで /api/v1/me -> 403" \
  "403" "suspended" "/api/v1/me" \
  -H "Authorization: Bearer ${TOKEN_M12}"

assert_case "[6b] 運用層（suspend）：停止済みの会員12のトークンで自分の ID を指定 -> 403" \
  "403" "suspended" "/api/v1/members/12" \
  -H "Authorization: Bearer ${TOKEN_M12}"

echo "=== [7a] 構成層（rate）：会員3のトークンで60回続けて要求 -> 途中から 429 で止まる ==="
# 前の実行の回数が残らないよう、枠が戻るまで待つ
sleep 3
curl -sS -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer ${TOKEN_M03}" \
  "${BASE}/api/v1/me?n=[1-60]" > "$TMP_LIST"
COUNT_ALL="$(grep -c . "$TMP_LIST" || true)"
COUNT_200="$(grep -c '^200$' "$TMP_LIST" || true)"
COUNT_429="$(grep -c '^429$' "$TMP_LIST" || true)"
FIRST_CODE="$(head -n 1 "$TMP_LIST")"
echo "REQUESTS:${COUNT_ALL} HTTP_200:${COUNT_200} HTTP_429:${COUNT_429} FIRST:${FIRST_CODE}"
if [ "$COUNT_ALL" != "60" ] || [ "$FIRST_CODE" != "200" ] || [ "$COUNT_429" -lt 1 ] || [ "$((COUNT_200 + COUNT_429))" != "60" ]; then
  echo "FAIL [7a]: expected first=200, at least one 429, and only 200/429 in 60 requests" >&2
  exit 1
fi
echo ""

echo "=== [7b] 構成層（rate）：直後でも、ほかのトークン（会員1）は巻き込まれない -> 200 ==="
CODE="$(curl -sS -o "$TMP_BODY" -w '%{http_code}' -H "Authorization: Bearer ${TOKEN_M01}" "${BASE}/api/v1/me")"
echo "HTTP_STATUS:${CODE}"
if [ "$CODE" != "200" ]; then
  echo "FAIL [7b]: expected HTTP 200, got ${CODE}" >&2
  exit 1
fi
echo ""

echo "=== [7c] 構成層（rate）：トークンの後ろにタブを足した Authorization は、認証そのものが通らない -> 401 ==="
# 入口が数えた相手と API が認証する相手を同じにしてあるので、書き方を変えて別の枠で数えさせることはできない
CODE="$(curl -sS -o "$TMP_BODY" -w '%{http_code}' -H "$(printf 'Authorization: Bearer %s\t' "${TOKEN_M01}")" "${BASE}/api/v1/me")"
cat "$TMP_BODY"; echo ""
echo "HTTP_STATUS:${CODE}"
if [ "$CODE" != "401" ]; then
  echo "FAIL [7c]: expected HTTP 401, got ${CODE}" >&2
  exit 1
fi
echo ""

echo "=== [8] 監査ログ：この実行で拒否した要求が、誰が誰の情報を求めたかと一緒に残っている ==="
# この実行だけの ID を会員2のトークンで要求し、その拒否の記録があるかを確かめる（ID は出力では <run-id> と表示する）
for SUFFIX in "" "/contact"; do
  CODE="$(curl -sS -o "$TMP_BODY" -w '%{http_code}' -H "Authorization: Bearer ${TOKEN_M02}" "${BASE}/api/v1/members/${RUN_TARGET_ID}${SUFFIX}")"
  echo "GET /api/v1/members/<run-id>${SUFFIX} (member 2): HTTP_STATUS:${CODE}"
  if [ "$CODE" != "403" ]; then
    echo "FAIL [8]: expected HTTP 403 for /api/v1/members/<run-id>${SUFFIX}, got ${CODE}" >&2
    exit 1
  fi
done
AUDIT_OK=0
MISSING=""
for i in $(seq 1 5); do
  # 実行の初めに控えた行数より後ろ（＝この実行で出た行）だけを見る
  docker compose logs --no-color api 2>/dev/null | tail -n "+$((AUDIT_BASE_LINES + 1))" > "$TMP_LIST" || true
  MISSING=""
  for WANT in \
    "lab_audit route=member actor=1 target=2 decision=deny" \
    "lab_audit route=contact actor=1 target=2 decision=deny" \
    "lab_audit route=auth actor=12 target=- decision=deny reason=suspended" \
    "lab_audit route=auth actor=- target=- decision=deny reason=unauthenticated" \
    "lab_audit route=member actor=2 target=${RUN_TARGET_ID} decision=deny" \
    "lab_audit route=contact actor=2 target=${RUN_TARGET_ID} decision=deny"; do
    if ! grep -qF -- "$WANT" "$TMP_LIST"; then
      MISSING="${MISSING}${WANT}"$'\n'
    fi
  done
  if [ -z "$MISSING" ]; then
    AUDIT_OK=1
    break
  fi
  sleep 1
done
grep 'decision=deny' "$TMP_LIST" | sed 's/^[^|]*| //' | sed "s/target=${RUN_TARGET_ID} /target=<run-id> /" | sort -u || true
if [ "$AUDIT_OK" != "1" ]; then
  echo "FAIL [8]: these deny records from this run were not found in the api log:" >&2
  printf '%s' "$MISSING" | sed "s/target=${RUN_TARGET_ID} /target=<run-id> /" >&2
  exit 1
fi
echo ""

echo "ALL FIXED VERIFICATION CHECKS PASSED"
