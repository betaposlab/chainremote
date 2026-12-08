#!/usr/bin/env bash
# 거래처 에이전트 새 버전 배포 — 3단계 룰 오케스트레이터.
#
# ★빌드는 안 한다. 빌드는 윈컴에서 별도(수동 빌드 워크플로 유지 — 메모리 feedback_no_
#   autobuild_workflow). 이 스크립트는 "이미 빌드된 setup.exe" 를 받아 배포 채널에만 반영한다.
#
# 3단계 룰(에이전트 버전업 시 반드시 전부) — 셋 다 agent-push.json 하나가 정한다:
#   1. 각 대리점 [에이전트 다운로드]  → agent-push.json 참조(자동).
#   2·3. 기존 거래처 업데이트          → agent-push.json 의 auto_rollout 이 true 면 서버가 하트비트마다
#                                         구버전 매장에 스스로 푸시를 잡는다(2026-07-20~, 당일 창 + 1시간
#                                         무작위 분산). 사람이 [전체 일괄 푸시]를 누를 필요가 없다.
#                                         AUTO_ROLLOUT=0 이면 스테이징만 — 일괄 푸시도 막히고 [푸시]
#                                         한 대만 된다. 그 한 대로 검증한 뒤 같은 exe 로 AUTO_ROLLOUT=1.
#
# ★2026-08-14 이전엔 [4] 스텝 자료실(betaposlab.com/staff)이 있었다. 폐지했다 — 관리 패널이
#   Agent·HQ·ChainGo 를 다 주므로 완전히 중복이었고, 직원이 받는 경로가 둘이면 한쪽이 낡는다.
#   같이 사라진 것: 빈 키 exe 를 자료실에 못 올리게 막던 카페리치 가드(2026-07-09)와
#   그 우회로였던 publish-staff-overlay.sh. 지킬 대상이 없어졌다 — 지금 사람이 받는 유일한
#   경로인 패널은 다운로드 시점에 서버가 오버레이를 얹으므로 빈 키가 나갈 길 자체가 없다.
#
# 즉: 이 스크립트가 agent-push.json 을 바꾸는 순간이 발행이다(자동 롤아웃 켜짐이면 곧장 퍼진다).
#     ★2026-12-08 까지 끝에 "[전체 일괄 푸시]를 손으로 누르라"는 안내가 남아 있었다 — 자동 롤아웃
#     이전의 절차라 틀린 안내였다.
#
# 사용: ./deploy/publish/release-agent.sh <ChainRemote_Agent_Setup_vX.Y.Z.exe> ["릴리즈노트"]

set -euo pipefail

EXE="${1:-}"
NOTES="${2:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "$EXE" || ! -f "$EXE" ]]; then
  echo "사용법: $0 <ChainRemote_Agent_Setup_vX.Y.Z.exe 경로> [릴리즈노트]" >&2
  exit 1
fi

# ── [1·3단계] NAS 업로드 + agent-push.json 갱신 (대리점 다운로드 + 일괄푸시 소스) ─────────
echo "════ [1·3단계] NAS 업로드 + agent-push.json 갱신 ════"
bash "$SCRIPT_DIR/publish-agent-push-meta.sh" "$EXE" "$NOTES"

# ── 끝 안내 ───────────────────────────────────────────────────────────────────────────
echo ""
if [[ "${AUTO_ROLLOUT:-1}" == "0" ]]; then
  echo "════ 스테이징만 했습니다(자동 롤아웃 꺼짐) ════"
  echo "  패널 → 거래처 → 시험 기기 한 대에 [⬆ 푸시] → 적용·새 버전 보고를 확인한 뒤"
  echo "  같은 exe 로 AUTO_ROLLOUT=1 을 붙여 이 스크립트를 다시 돌리면 켜집니다(재빌드 금지)."
else
  echo "════ 자동 롤아웃 켜짐 — 손으로 누를 것 없음 ════"
  echo "  온라인 매장은 다음 보고(10분 이내) 때 푸시가 잡히고 1시간 안에 무작위로 설치됩니다."
  echo "  꺼져 있던 매장은 켜져서 보고할 때 잡힙니다. 내부 기기(is_internal)는 빠지니 필요하면 [⬆ 푸시] 한 대씩."
fi
