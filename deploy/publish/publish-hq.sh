#!/usr/bin/env bash
# HQ(본사 앱) 새 버전 발행 — latest.json 의 hq 채널 갱신 + NAS exe 업로드.
# 각 HQ 가 24h 폴링 + 버튼으로 이 latest.json 을 보고 스스로 사일런트 자동업뎃한다.
#
# ⚠★ latest.json 은 2채널 포맷 { "hq": {...}, "agent": {...} } 이다. 이 스크립트는 hq 채널만
#   교체하고 agent 채널(0.0.0 영구 비활성)은 그대로 보존한다 — python 으로 .hq 만 갈아끼운다.
#   옛 deploy/release.sh 가 latest.json 을 flat 포맷으로 통째로 덮어써 HQ 채널을 파괴한 지뢰의
#   교훈(2026-07-09 그 release.sh 삭제). 이 스크립트는 절대 agent 채널을 건드리지 않는다.
#
# 사용: ./deploy/publish/publish-hq.sh <ChainRemote_HQ_Setup_vX.Y.Z.exe> ["릴리즈노트"]

set -euo pipefail

EXE="${1:-}"
NOTES="${2:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"

if [[ -z "$EXE" || ! -f "$EXE" ]]; then
  echo "사용법: $0 <ChainRemote_HQ_Setup_vX.Y.Z.exe 경로> [릴리즈노트]" >&2
  exit 1
fi

VERSION=$(grep -oE 'CHAINREMOTE_VERSION: &str = "[^"]+"' "$REPO/src/chainremote_version.rs" | sed -E 's/.*"([^"]+)".*/\1/')
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "✗ ERROR — 버전 형식 오류: '$VERSION'" >&2; exit 1
fi
EXPECTED_NAME="ChainRemote_HQ_Setup_v${VERSION}.exe"
if [[ "$(basename "$EXE")" != "$EXPECTED_NAME" ]]; then
  echo "✗ ERROR — 파일명($(basename "$EXE"))이 src 버전($VERSION)과 불일치. 기대: $EXPECTED_NAME" >&2
  exit 1
fi

# ★ChainGo 가 먼저 올라가 있어야 hq 채널을 바꾼다(2026-12-08).
#   패널 [ChainGo 다운로드] 는 latest.json 의 hq 버전으로 아래 주소의 ChainGo_v{버전}.exe 로
#   보낸다(ChainRemotePanel app/api/tenants/[id]/chaingo 의 LANDING_DOWNLOADS — 주소를 바꾸면
#   양쪽을 같이). hq 채널이 먼저 바뀌면 ChainGo 가 올라갈 때까지 그 버튼이 404 였다(1.4.171 때
#   약 4분). release-full.sh hq 는 이 순서를 지키고, 이 스크립트를 따로 돌릴 때도 여기서 막는다.
#   아무것도 건드리기 전에 본다 — 막히면 NAS·latest.json·push.json 모두 그대로다.
CHAINGO_URL="https://betaposlab.com/chainremote/downloads/ChainGo_v${VERSION}.exe"
CG_CODE="$(curl -s -o /dev/null -w '%{http_code}' -I --max-time 20 "$CHAINGO_URL" || true)"
if [[ "$CG_CODE" != "200" ]]; then
  echo "✗ ERROR — ChainGo_v${VERSION}.exe 가 아직 랜딩에 없습니다(HTTP $CG_CODE)." >&2
  echo "  이대로 latest.json 을 바꾸면 패널 [ChainGo 다운로드] 가 404 가 됩니다. 먼저 올리세요:" >&2
  echo "    ./deploy/publish/release-chaingo.sh" >&2
  echo "    ./deploy/publish/publish-landing.sh --stage-chaingo dist/ChainGo_v${VERSION}.exe" >&2
  exit 1
fi
echo "[확인] ChainGo_v${VERSION}.exe 가 랜딩에 있음 — 패널 버튼이 끊기지 않습니다"

NAS_HOST="${NAS_HOST:-chang@192.168.68.103}"
NAS_WEB_DIR="${NAS_WEB_DIR:-/volume1/web/chainremote}"
PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-https://sepani.synology.me/chainremote}"
SHA256=$(shasum -a 256 "$EXE" | awk '{print $1}')
SIZE=$(stat -f %z "$EXE" 2>/dev/null || stat -c %s "$EXE")
RELEASED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
REMOTE_PATH="$NAS_WEB_DIR/$EXPECTED_NAME"

echo "[검증] HQ v$VERSION sha256=$SHA256 size=$SIZE"

# 1. exe 원자적 업로드(.partial + NAS측 sha 재검증 + mv).
echo "[1/3] NAS 업로드 (atomic)..."
TMP="$REMOTE_PATH.partial"
ssh "$NAS_HOST" "cat > $TMP && chmod 644 $TMP" < "$EXE"
NAS_SHA=$(ssh "$NAS_HOST" "sha256sum $TMP | awk '{print \$1}'")
if [[ "$NAS_SHA" != "$SHA256" ]]; then
  echo "✗ 업로드 무결성 실패 (nas=$NAS_SHA)" >&2; ssh "$NAS_HOST" "rm -f $TMP"; exit 1
fi
ssh "$NAS_HOST" "mv -f $TMP $REMOTE_PATH"
echo "    OK"

# 2. latest.json 의 hq 채널만 갱신 (★agent 채널 보존). 현재 파일을 받아 python 으로 .hq 교체.
echo "[2/3] latest.json hq 채널 갱신 (agent 채널 보존)..."
CUR_JSON=$(curl -sS --max-time 10 "$PUBLIC_BASE_URL/latest.json" || echo "")
NEW_JSON=$(EXE_URL="$PUBLIC_BASE_URL/$EXPECTED_NAME" VER="$VERSION" SHA="$SHA256" SZ="$SIZE" \
  RAT="$RELEASED_AT" NT="$NOTES" python3 - "$CUR_JSON" <<'PY'
import json, os, sys
cur = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    data = json.loads(cur) if cur.strip() else {}
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}
# ★agent 채널은 그대로 둔다. 없으면 옛 비활성 기본값을 넣어 유지.
data.setdefault("agent", {"version": "0.0.0", "url": "", "sha256": "", "size": 0,
    "released_at": "2026-05-29T08:11:00Z",
    "notes": "v1.3.4- old Agent latest.json channel permanently disabled."})
data["hq"] = {
    "version": os.environ["VER"], "url": os.environ["EXE_URL"],
    "sha256": os.environ["SHA"], "size": int(os.environ["SZ"]),
    "released_at": os.environ["RAT"], "notes": os.environ["NT"],
}
print(json.dumps(data, ensure_ascii=False, indent=2))
PY
)
# 조립된 JSON 이 유효하고 agent 채널이 살아있는지 로컬 재검증 후에만 발행.
if ! printf '%s' "$NEW_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert "hq" in d and "agent" in d, "채널 누락"' 2>/dev/null; then
  echo "✗ ERROR — 조립된 latest.json 이 무효거나 채널 누락 — 발행 중단(NAS 안 건드림):" >&2
  echo "$NEW_JSON" >&2; exit 1
fi
ssh "$NAS_HOST" "cat > $NAS_WEB_DIR/latest.json.tmp && mv -f $NAS_WEB_DIR/latest.json.tmp $NAS_WEB_DIR/latest.json" <<< "$NEW_JSON"
echo "    OK (hq=$VERSION, agent 보존)"

# 2.5. push.json 발행 — 5분 즉시 채널. latest.json(24h 폴링)만 갱신하면 절전·원격세션 보류가
#   잦은 기기는 며칠씩 옛 버전에 머문다(2026-07-15 집 윈컴 1.4.55 잔류 실사고). timestamp 가
#   바뀌면 각 HQ 가 깨어있고 세션 없는 첫 5분 틱에 latest.json 을 재확인해 즉시 적용한다.
#   이 단계를 빼먹는 실수를 코드로 봉인 — 릴리즈마다 자동으로 종이 울린다.
echo "[2.5/4] push.json 발행 (5분 즉시 채널)..."
PUSH_JSON=$(VER="$VERSION" NT="$NOTES" python3 - <<'PY'
import json, os, datetime
print(json.dumps({
    "version": os.environ["VER"],
    "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "notes": os.environ.get("NT", ""),
}, ensure_ascii=False))
PY
)
ssh "$NAS_HOST" "cat > $NAS_WEB_DIR/push.json.tmp && mv -f $NAS_WEB_DIR/push.json.tmp $NAS_WEB_DIR/push.json" <<< "$PUSH_JSON"
echo "    OK (push timestamp 갱신 — 각 HQ 5분 내 반응)"

# 3. 공개 URL 검증 (hq 버전 반영 + agent 채널 생존).
echo "[3/3] 공개 latest.json 검증..."
for attempt in 1 2 3; do
  sleep 1
  LIVE=$(curl -sS --max-time 10 "$PUBLIC_BASE_URL/latest.json" || echo "")
  OK=$(printf '%s' "$LIVE" | python3 -c 'import json,sys
try:
 d=json.load(sys.stdin); print("Y" if d.get("hq",{}).get("version")=="'"$VERSION"'" and "agent" in d else "N")
except: print("N")' 2>/dev/null || echo "N")
  [[ "$OK" == "Y" ]] && break
  echo "    (재시도 $attempt/3)"
done
if [[ "$OK" != "Y" ]]; then
  echo "✗ ERROR — 발행 후 latest.json 검증 실패 (hq 버전 불일치 또는 agent 채널 소실)" >&2; exit 1
fi
echo "    OK"

echo ""
echo "✅ HQ v$VERSION 발행 완료 — 각 HQ 가 24h 폴링/버튼으로 자동업뎃."
echo "   latest.json hq=$VERSION (agent 채널 보존), NAS exe."
