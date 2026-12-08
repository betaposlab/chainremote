#!/usr/bin/env bash
# 영업 랜딩(betaposlab.com/chainremote) 배포 — 배포처 4곳 룰의 [4]번.
#
# ★★거래처 Agent 는 여기 절대 안 올린다 — 코드로 차단한다(아래 가드).
#   Agent 설치본에는 대리점 식별자(tenant-slug + enroll-key)가 박힌다. 공개 페이지에
#   한 벌을 올리면 누가 받아 설치하든 전부 betaposlab 소속으로 등록돼 멀티테넌트
#   격리가 깨진다(2026-07-22 Chang 지적). 거래처용의 유효한 경로는 각 대리점이
#   자기 관리패널에서 받는 것 하나뿐이다. 랜딩엔 그 안내 문구만 둔다.
#   HQ·ChainGo 는 반대다 — 설치본에 대리점 정보가 없고 로그인으로 갈리므로 공개 배포가 안전.
#
# 올리는 것: HQ 설치파일 + ChainGo + index.html(버전 표기·링크 자동 교체)
#   버전은 NAS latest.json(hq 채널)이 진실 원천. 사람이 HTML 을 손으로 고치지 않는다
#   — 그렇게 하다가 v1.4.16 으로 6주 방치된 게 이 스크립트를 만든 이유다.
#
# 사용: ./deploy/publish/publish-landing.sh [ChainGo_vX.Y.Z.exe 경로]
#       ./deploy/publish/publish-landing.sh --stage-chaingo <ChainGo_vX.Y.Z.exe 경로>
#         → ChainGo 파일만 downloads 에 올리고 공개 주소로 확인한다. 페이지는 안 건드린다.
#           release-full.sh hq 가 latest.json 을 바꾸기 **전에** 부른다(아래 그 블록 설명).
#   Cafe24 비번 = 환경변수 CAFE24_PW, 없으면 FileZilla 설정에서 런타임 추출.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOST="betaposlab.com"
USER="betapos"
REMOTE_DIR="www/chainremote"
PUBLIC_BASE="https://betaposlab.com/chainremote"
INDEX_SRC="$REPO/deploy/web/chainremote/index.html"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "════ 영업 랜딩 배포 (betaposlab.com/chainremote) ════"

# ── 비번 ────────────────────────────────────────────────────────────────────
PW="${CAFE24_PW:-}"
if [[ -z "$PW" ]]; then
  PW="$(python3 - <<'PY'
import re, base64, os, sys
p = os.path.expanduser('~/.config/filezilla/recentservers.xml')
try:
    h = open(p, encoding='utf-8', errors='replace').read()
except OSError:
    sys.exit(0)
for m in re.finditer(r'<Server>.*?</Server>', h, re.S):
    s = m.group(0)
    if 'betaposlab.com' in s:
        q = re.search(r'<Pass encoding="base64">([^<]*)</Pass>', s)
        if q:
            print(base64.b64decode(q.group(1)).decode())
            break
PY
)"
fi
if [[ -z "$PW" ]]; then
  echo "✗ Cafe24 비번을 못 찾음 — CAFE24_PW 환경변수로 주세요." >&2
  exit 1
fi

# ── 공개 주소 대조 도구 ─────────────────────────────────────────────────────
# ★덮어쓴 파일은 올린 직후 잠깐 옛 판이 나온다. 2026-12-08 HQ 1.4.171 때 업로드 몇 초 뒤
#   읽은 index.html 이 옛 판이었고 30초쯤 지나 새 판으로 바뀌었다(Cafe24 앞단 openresty).
#   그 한 번으로 검증이 멈추면 뒤의 [6/6] 옛 파일 정리와 [7/7] 626.kr/main 갱신이 통째로
#   빠져 626.kr 만 옛 버전으로 남는다. 그래서 공개 주소는 기다려 가며 다시 읽고, 3분이
#   지나도 옛 판이면 그때 실패로 본다. 같은 이름으로 다시 올린 실행파일도 같은 일을 겪는다.
LIVE_FILE="$WORK/live.bin"
live_until() { # $1=URL $2=확인 함수(받은 파일, 나머지 인자) — 3분 안에 통과하면 0
  local url="$1" check="$2" i
  shift 2
  for i in $(seq 1 18); do
    if curl -fsS --max-time 120 "$url" -o "$LIVE_FILE" && "$check" "$LIVE_FILE" "$@"; then
      return 0
    fi
    if (( i < 18 )); then sleep 10; fi
  done
  return 1
}
same_sha() { [[ "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$2" ]]; }
has_text() { grep -qF "$2" "$1"; }

# ── ChainGo 미리 올리기 (--stage-chaingo) ───────────────────────────────────
# 패널 [ChainGo 다운로드] 는 latest.json 의 hq 버전으로 downloads/ChainGo_v{버전}.exe 를 찾아
#   보낸다(ChainRemotePanel app/api/tenants/[id]/chaingo). 예전 release-full.sh hq 는 latest.json
#   을 먼저 바꾸고 ChainGo 를 그 뒤에 빌드·업로드해서, 그 사이 버튼이 404 였다(2026-12-08
#   HQ 1.4.171 때 약 4분, 빌드가 길면 15분, 빌드가 실패하면 고칠 때까지).
# 그래서 latest.json 을 바꾸기 전에 ChainGo 파일만 새 이름으로 먼저 올려 둔다. 페이지는 아직
#   옛 링크를 가리키므로 방문자에게 달라지는 것은 없다. publish-hq.sh 는 이 파일이 공개 주소에
#   없으면 latest.json 을 바꾸지 않는다.
if [[ "${1:-}" == "--stage-chaingo" ]]; then
  CG_SRC="${2:-}"
  CG_FILE="$(basename "$CG_SRC")"
  if [[ ! -f "$CG_SRC" || ! "$CG_FILE" =~ ^ChainGo_v[0-9]+\.[0-9]+\.[0-9]+\.exe$ ]]; then
    echo "사용법: $0 --stage-chaingo <dist/ChainGo_vX.Y.Z.exe>" >&2
    exit 1
  fi
  echo "[미리 올리기] $CG_FILE → $PUBLIC_BASE/downloads/ (페이지는 그대로)"
  cp "$CG_SRC" "$WORK/$CG_FILE"
  CG_SHA="$(shasum -a 256 "$WORK/$CG_FILE" | cut -d' ' -f1)"
  lftp -e "set sftp:auto-confirm yes; set net:timeout 20; put -O $REMOTE_DIR/downloads $WORK/$CG_FILE; quit" \
    -u "$USER","$PW" "sftp://$HOST:22" >/dev/null
  if live_until "$PUBLIC_BASE/downloads/$CG_FILE" same_sha "$CG_SHA"; then
    echo "    ✓ 공개 주소에서 받아 sha 확인 — latest.json 을 바꿔도 패널 버튼이 끊기지 않습니다"
    exit 0
  fi
  echo "✗ $CG_FILE 을 올렸지만 3분 안에 공개 주소에서 같은 파일을 받지 못했습니다." >&2
  exit 1
fi

# ── [1/6] 최신 HQ 정보 (latest.json = 진실 원천) ────────────────────────────
echo "[1/6] latest.json 에서 최신 HQ 확인..."
LATEST="$(curl -fsS https://sepani.synology.me/chainremote/latest.json)"
VERSION="$(printf '%s' "$LATEST" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hq"]["version"])')"
HQ_URL="$(printf '%s' "$LATEST" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hq"]["url"])')"
HQ_SHA="$(printf '%s' "$LATEST" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hq"]["sha256"])')"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "✗ 버전 형식 오류: $VERSION" >&2; exit 1; }
HQ_NAME="ChainRemote_HQ_Setup_v${VERSION}.exe"
CHAINGO_NAME="ChainGo_v${VERSION}.exe"
# 페이지가 가리키는 이름. 아래에서 CHAINGO_NAME 은 "이번에 올릴 게 있나"로 비워질 수 있는데,
# [6/7] 정리는 "페이지가 가리키는 것"을 기준으로 지워야 한다 — 그러지 않으면 로컬에 산출물이
# 없는 날 랜딩만 갱신했다가 멀쩡히 살아있던 ChainGo 를 지워, 링크만 남고 파일은 404 가 된다.
CHAINGO_LINKED="$CHAINGO_NAME"
echo "    최신 = v$VERSION"

# ── [2/6] 올릴 파일 준비 + 무결성 확인 ──────────────────────────────────────
echo "[2/6] 파일 준비..."
curl -fsS "$HQ_URL" -o "$WORK/$HQ_NAME"
GOT="$(shasum -a 256 "$WORK/$HQ_NAME" | cut -d' ' -f1)"
[[ "$GOT" == "$HQ_SHA" ]] || { echo "✗ HQ sha 불일치 (기대 $HQ_SHA / 받음 $GOT)" >&2; exit 1; }
echo "    HQ  ✓ $HQ_NAME (sha 확인)"

CHAINGO_SRC="${1:-$REPO/dist/$CHAINGO_NAME}"
if [[ -f "$CHAINGO_SRC" ]]; then
  cp "$CHAINGO_SRC" "$WORK/$CHAINGO_NAME"
  echo "    ChainGo ✓ $CHAINGO_NAME"
else
  # 올릴 ChainGo 가 없다. 그래도 페이지는 아래에서 ChainGo_v{이번 버전} 을 가리키게 바뀐다.
  #   그 파일이 이미 서버에 있으면(같은 버전 재발행) 그대로 진행하고, 없으면 **올리기 전에**
  #   멈춘다. 예전엔 올린 뒤에 검증해서, 멈췄을 땐 이미 링크가 404 인 페이지가 라이브였다
  #   (2026-10-02 HQ 1.4.151 — ChainGo 동반 빌드가 일시 실패한 날). 멈추면 라이브 페이지는
  #   직전 버전(HQ·ChainGo 둘 다 실재하는 파일) 그대로 남는다.
  CG_CODE="$(curl -s -o /dev/null -w '%{http_code}' -I --max-time 20 "$PUBLIC_BASE/downloads/$CHAINGO_NAME" || true)"
  if [[ "$CG_CODE" == "200" ]]; then
    echo "    ChainGo — 로컬 산출물은 없지만 서버에 $CHAINGO_NAME 이 이미 있어 그대로 가리킨다."
    CHAINGO_NAME=""
  else
    echo "✗ ChainGo 산출물 없음($CHAINGO_SRC) — 서버에도 $CHAINGO_NAME 이 없다(HTTP $CG_CODE)." >&2
    echo "  이대로 올리면 랜딩의 ChainGo 링크가 404 가 된다. 랜딩은 건드리지 않고 멈춘다." >&2
    echo "  ./deploy/publish/release-chaingo.sh 로 빌드한 뒤 이 스크립트를 다시 돌릴 것." >&2
    exit 1
  fi
fi

# ── [3/6] index.html 버전 표기/링크 교체 ────────────────────────────────────
echo "[3/6] index.html 버전 교체..."
python3 - "$INDEX_SRC" "$WORK/index.html" "$VERSION" <<'PY'
import re, sys
src, dst, ver = sys.argv[1], sys.argv[2], sys.argv[3]
h = open(src, encoding='utf-8').read()
h = re.sub(r'ChainRemote_HQ_Setup_v[0-9.]+\.exe', f'ChainRemote_HQ_Setup_v{ver}.exe', h)
h = re.sub(r'ChainGo_v[0-9.]+\.exe', f'ChainGo_v{ver}.exe', h)
h = re.sub(r'본사 직원용 · v[0-9.]+', f'본사 직원용 · v{ver}', h)
h = re.sub(r'포터블 · 무흔적 · v[0-9.]+', f'포터블 · 무흔적 · v{ver}', h)
h = re.sub(r'(class="hqver">)v[0-9.]+', rf'\1v{ver}', h)

# ★잔여 버전 가드 — 위 패턴 목록은 표기 자리가 늘어날 때마다 낡는다. 실제로 히어로 목업의
#   hqver 배지가 이 목록 밖에 있어 랜딩에만 옛 버전이 굳어 있었다. 사람이 목록을 갱신하길
#   기대하는 대신, 치환 결과에 우리 버전 표기가 하나라도 남아 있으면 발행을 멈춘다.
#   @v1.3.9 같은 외부 CDN 핀은 우리 것이 아니라 제외한다.
stale = sorted(set(re.findall(r'(?<!@)v[0-9]+\.[0-9]+\.[0-9]+', h)) - {f'v{ver}'})
if stale:
    sys.exit(f"✗ 랜딩에 갱신 안 된 버전 표기가 남았습니다: {', '.join(stale)} (기대 v{ver})\n"
             f"  publish-landing.sh 의 치환 패턴에 그 자리를 추가하세요.")
open(dst, 'w', encoding='utf-8').write(h)
PY

# ★가드 — Agent 가 랜딩에 섞여 들어가는 걸 코드로 막는다(사람 주의력에 맡기지 않는다).
if grep -qE 'downloads/[^"]*Agent[^"]*\.exe' "$WORK/index.html"; then
  echo "✗ index.html 에 Agent 다운로드 링크가 있습니다 — 랜딩엔 Agent 를 올리지 않습니다." >&2
  echo "  거래처용은 각 대리점 관리패널에서만 받아야 소속이 제대로 박힙니다." >&2
  exit 1
fi
echo "    ✓ Agent 링크 없음 확인"

# ── [4/6] 업로드 ────────────────────────────────────────────────────────────
echo "[4/6] 업로드..."
UP="set sftp:auto-confirm yes; set net:timeout 20;"
UP+=" put -O $REMOTE_DIR/downloads $WORK/$HQ_NAME;"
[[ -n "$CHAINGO_NAME" ]] && UP+=" put -O $REMOTE_DIR/downloads $WORK/$CHAINGO_NAME;"
UP+=" put -O $REMOTE_DIR $WORK/index.html;"
# ★개인정보처리방침도 같이 올린다(2026-08-20). 종전엔 index.html 만 올려서, 방침을 고쳐도
#   반영될 길이 없었다 — 실제로 6월 파일이 두 달 넘게 그대로였고 그 사이 서버가 클라우드로
#   옮겨져 "외부 위탁 없음"이 사실과 반대가 돼 있었다. 626.kr 판은 이 파일을 절대주소로
#   가리키므로(아래 [7/7]) 여기 한 벌만 올리면 두 주소가 같은 방침을 본다.
UP+=" put -O $REMOTE_DIR $(dirname "$INDEX_SRC")/privacy.html;"
# 이용약관도 같은 이유로 함께 올린다 — 페이지가 가리키는 문서는 전부 이 한 곳에서 나가야
#   한 벌만 낡는 일이 없다.
UP+=" put -O $REMOTE_DIR $(dirname "$INDEX_SRC")/terms.html; quit"
# ★사이트맵은 여기 올리지 않는다(2026-09-02). 정본(canonical)이 626.kr/main/ 이고,
#   사이트맵은 자기가 놓인 호스트의 주소만 담을 수 있다 — Cafe24 에 두고 626.kr 주소를
#   적으면 무효다. 아래 [7/7] 에서 클라우드로 올린다.
lftp -e "$UP" -u "$USER","$PW" "sftp://$HOST:22" >/dev/null
echo "    ✓ 업로드 완료"

# ── [5/6] 공개 URL 로 실제 확인 (올렸다고 믿지 않는다) ──────────────────────
echo "[5/6] 공개 URL 검증..."
fail=0
verify() { # $1=파일명 $2=기대sha(옵션)
  local u="$PUBLIC_BASE/downloads/$1" code
  if [[ -n "${2:-}" ]]; then
    # 같은 이름으로 다시 올린 경우(같은 버전 재발행) 잠깐 옛 바이트가 나올 수 있어 기다려 본다.
    if live_until "$u" same_sha "$2"; then
      echo "    ✓ $1"
    else
      echo "    ✗ $1 → 3분을 기다려도 못 받거나 sha 불일치"; fail=1
    fi
    return 0
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' -I "$u")"
  if [[ "$code" != "200" ]]; then echo "    ✗ $1 → HTTP $code"; fail=1; return 0; fi
  echo "    ✓ $1"
}
verify "$HQ_NAME" "$HQ_SHA"
if [[ -n "$CHAINGO_NAME" ]]; then
  verify "$CHAINGO_NAME" "$(shasum -a 256 "$WORK/$CHAINGO_NAME" | cut -d' ' -f1)"
else
  # 안 올렸어도 페이지는 이 파일을 가리킨다. 링크가 404 인 채로 발행을 끝내지 않는다.
  verify "$CHAINGO_LINKED"
fi
# 방침도 실제로 받아 본다 — 올렸다고 믿지 않는 원칙은 여기에도 적용된다.
#   덮어쓴 HTML 은 잠깐 옛 판이 나오므로(맨 위 live_until 설명) 기다려 가며 다시 읽는다.
for DOC in privacy.html terms.html; do
  D_LOCAL="$(shasum -a 256 "$(dirname "$INDEX_SRC")/$DOC" | cut -d' ' -f1)"
  if live_until "$PUBLIC_BASE/$DOC" same_sha "$D_LOCAL"; then
    echo "    ✓ $DOC"
  else
    echo "    ✗ $DOC → 3분을 기다려도 올린 것과 내용이 다름"; fail=1
  fi
done
if live_until "$PUBLIC_BASE/" has_text "$HQ_NAME"; then
  grep -qE 'downloads/[^"]*Agent[^"]*\.exe' "$LIVE_FILE" && { echo "    ✗ 라이브 페이지에 Agent 링크가 남아있음"; fail=1; }
else
  echo "    ✗ 3분을 기다려도 페이지가 $HQ_NAME 을 안 가리킴"; fail=1
fi
[[ $fail -eq 0 ]] || { echo "✗ 검증 실패 — 위 항목 확인 필요." >&2; exit 1; }
echo "    ✓ 페이지 표기 일치"

# ── [6/6] 옛 파일 정리 (Agent 잔재 포함) ────────────────────────────────────
echo "[6/6] 옛 파일 정리..."
OLD="$(lftp -e "set sftp:auto-confirm yes; cls -1 $REMOTE_DIR/downloads/; quit" -u "$USER","$PW" "sftp://$HOST:22" 2>/dev/null \
      | sed "s#.*/##" | grep -E '\.exe$' | grep -vE "^($HQ_NAME|$CHAINGO_LINKED)$" || true)"
if [[ -n "$OLD" ]]; then
  DEL="set sftp:auto-confirm yes;"
  while IFS= read -r o; do
    [[ -z "$o" ]] && continue
    DEL+=" rm -f $REMOTE_DIR/downloads/$o;"
    echo "    삭제: $o"
  done <<< "$OLD"
  DEL+=" quit"
  lftp -e "$DEL" -u "$USER","$PW" "sftp://$HOST:22" >/dev/null || true
else
  echo "    (지울 것 없음)"
fi


# ── [7/7] 626.kr/main 동시 배포 (클라우드가 직접 페이지를 낸다) ─────────────
#   Chang 요구(2026-08-05): 짧은 주소가 betaposlab 으로 튕기지 않고 그대로 열릴 것.
#   ★설치파일은 여기 올리지 않는다 — 35MB × 방문자를 클라우드 트래픽(하루 33GB)으로
#   받을 이유가 없다. HTML/로고(수십 KB)만 클라우드가 내고, 다운로드 링크와
#   privacy.html 은 Cafe24 절대주소로 바꿔 그쪽에서 받게 한다.
echo "[7/7] 626.kr/main 동시 배포..."
CLOUD="root@115.68.192.153"
CLOUD_DIR="/opt/chainremote/web/main"
python3 - "$WORK/index.html" "$WORK/index-cloud.html" "$PUBLIC_BASE" <<'PYC'
import re, sys
src, dst, base = sys.argv[1], sys.argv[2], sys.argv[3]
h = open(src, encoding='utf-8').read()
h = h.replace('href="downloads/', 'href="%s/downloads/' % base)
h = h.replace('href="privacy.html"', 'href="%s/privacy.html"' % base)
h = h.replace('href="terms.html"', 'href="%s/terms.html"' % base)
open(dst, 'w', encoding='utf-8').write(h)
PYC
if ssh -o BatchMode=yes -o ConnectTimeout=10 "$CLOUD" "mkdir -p $CLOUD_DIR" 2>/dev/null; then
  scp -o BatchMode=yes -q "$WORK/index-cloud.html" "$CLOUD:$CLOUD_DIR/index.html"
  scp -o BatchMode=yes -q "$(dirname "$INDEX_SRC")/logo.png" "$CLOUD:$CLOUD_DIR/logo.png"
  # 소개 영상(2026-10-15) — 사용방법 섹션의 15초 무음 루프. ★여기(클라우드)에만 둔다. Cafe24 는
  #   일일 트래픽 한도가 있어 방문마다 받는 4.6MB 를 두기엔 맞지 않고, 클라우드 한도(하루 33GB)로는
  #   7,000회 분량이다. 두 주소의 페이지가 모두 https://626.kr/main/media/ 절대주소를 본다.
  MEDIA_SRC="$(dirname "$INDEX_SRC")/media"
  if [[ -f "$MEDIA_SRC/intro.mp4" && -f "$MEDIA_SRC/intro-poster.jpg" ]]; then
    ssh -o BatchMode=yes "$CLOUD" "mkdir -p $CLOUD_DIR/media"
    scp -o BatchMode=yes -q "$MEDIA_SRC/intro.mp4" "$MEDIA_SRC/intro-poster.jpg" "$CLOUD:$CLOUD_DIR/media/"
  else
    echo "✗ $MEDIA_SRC 에 intro.mp4 / intro-poster.jpg 가 없습니다 — 페이지가 가리키는 영상이 빠진 채 나갑니다." >&2
    exit 1
  fi
  # 사이트맵은 정본 호스트에 산다 — canonical 이 626.kr/main/ 이라 여기여야 유효하다.
  scp -o BatchMode=yes -q "$(dirname "$INDEX_SRC")/sitemap.xml" "$CLOUD:$CLOUD_DIR/sitemap.xml"
  # -L: /main → /main/ 301 을 따라간다(2026-08-06 슬래시 정규화 이후). 안 그러면 정상 배포를
  #     301 이라는 이유로 실패로 읽는다.
  CODE="$(curl -sL -o /dev/null -w '%{http_code}' --max-time 20 https://626.kr/main)"
  if [[ "$CODE" == "200" ]]; then
    curl -fsSL --max-time 20 https://626.kr/main | grep -q "$HQ_NAME" \
      && echo "    ✓ https://626.kr/main 갱신 (다운로드는 Cafe24 로)" \
      || echo "    ⚠ 626.kr/main 이 열리지만 버전 표기가 안 맞습니다 — 확인 필요"
    # 검색엔진에 제출할 주소라 404 면 제출 자체가 무의미하다.
    SM="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 https://626.kr/main/sitemap.xml)"
    [[ "$SM" == "200" ]] && echo "    ✓ https://626.kr/main/sitemap.xml" \
      || echo "    ⚠ sitemap.xml → HTTP $SM"
    # 영상은 "올렸다"가 아니라 **받아진다**까지 본다 — 크기가 같고, 구간 요청(206)에 답해야
    #   브라우저가 끝까지 안 받고도 재생을 시작한다.
    for m in intro.mp4 intro-poster.jpg; do
      LOCAL_SZ="$(stat -f%z "$MEDIA_SRC/$m" 2>/dev/null || stat -c%s "$MEDIA_SRC/$m")"
      LIVE_SZ="$(curl -sI --max-time 20 "https://626.kr/main/media/$m" | tr -d '\r' | awk 'tolower($1)=="content-length:"{print $2}')"
      if [[ "$LIVE_SZ" == "$LOCAL_SZ" ]]; then
        echo "    ✓ https://626.kr/main/media/$m ($LIVE_SZ bytes)"
      else
        echo "    ✗ https://626.kr/main/media/$m — 크기 불일치(로컬 $LOCAL_SZ / 공개 ${LIVE_SZ:-없음})" >&2
        exit 1
      fi
    done
    RANGE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -r 0-1023 https://626.kr/main/media/intro.mp4)"
    [[ "$RANGE" == "206" ]] && echo "    ✓ 구간 요청 206" || { echo "    ✗ 영상 구간 요청이 $RANGE — 재생이 끝까지 받은 뒤에야 시작됩니다" >&2; exit 1; }
  else
    echo "    ⚠ https://626.kr/main → HTTP $CODE (Caddy 설정 확인 필요). Cafe24 배포는 정상입니다."
  fi
else
  echo "    ⚠ 클라우드 접속 실패 — Cafe24 배포는 정상. 626.kr/main 은 옛 내용일 수 있습니다."
fi

echo ""
echo "✅ 랜딩 배포 완료 — betaposlab.com/chainremote + 626.kr/main, HQ v$VERSION${CHAINGO_NAME:+ + ChainGo}. Agent 는 의도적으로 없음."
