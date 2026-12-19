// 본사 앱 데이터 fetcher — 진실 원천은 관리 패널 DB.
// 거래처 목록(GET /api/customers), 즐겨찾기(GET/POST/DELETE /api/me/favorites),
// 그리고 remote_id ↔ customer UUID 매핑 캐시.
//
// 인증은 chainremote_auth::get_token() 의 Bearer JWT.
// http_request_sync 가 raw 를 {"body":"<json>"} 로 감싸 돌려주므로 HttpWrapper 로 한 번
// 풀고 안쪽 JSON 을 다시 from_str 한다.

use std::collections::HashMap;
use std::sync::Mutex;

use hbb_common::log;
use serde::Deserialize;

use crate::chainremote_auth;

/// 패널 customers 행 (필요한 필드만).
#[derive(Debug, Deserialize)]
struct CustomerRow {
    id: String,
    #[serde(rename = "remoteId")]
    remote_id: Option<String>,
    name: String,
    #[serde(rename = "contactName")]
    contact_name: Option<String>,
    address: Option<String>,
    notes: Option<String>,
    // 자가등록 상태: "active"(확정) | "pending"(미확정 후보). None 이면 확정으로 간주.
    // '전체 거래처' 탭 pending 표시 + 마스터 확정 버튼 게이트에 쓴다.
    #[serde(rename = "enrollStatus")]
    enroll_status: Option<String>,
    // 담당 직원. null/빈값 = 미배정("등록대기") — 아직 아무도 안 잡은 신규 거래처.
    #[serde(rename = "assignedUserId")]
    assigned_user_id: Option<String>,
    // 프로세스 arch("x86"=32비트 / "x64", 마이그020). 내부 진단용(어느 페이로드/버전 트랙).
    arch: Option<String>,
    // OS 표시(마이그021) — os="Windows 7/10/11", osBits="x64"/"x86"(네이티브 OS 비트수).
    //   전체 거래처 카드에 "Win7 · 64비트" 배지로 쓴다(arch=페이로드와 달라 OS 기준이 정확).
    os: Option<String>,
    #[serde(rename = "osBits")]
    os_bits: Option<String>,
    /// 무인접속 비밀번호(마이그 052). 패널이 **무인접속을 켠 대리점에만** 실어 보낸다.
    ///   있으면 접속할 때 사람 대신 넣는다 — `unattended_password()` 주석 참조.
    #[serde(rename = "unattendedPassword")]
    unattended_password: Option<String>,
    // 디스크 관제(마이그024) — bytes. 카드 여유공간 경고 배지용.
    #[serde(rename = "diskTotalBytes")]
    disk_total_bytes: Option<i64>,
    #[serde(rename = "diskFreeBytes")]
    disk_free_bytes: Option<i64>,
    #[serde(rename = "tempBytes")]
    temp_bytes: Option<i64>,
    // 관제 설정·상태(마이그028/036). 패널이 거래처 행을 통째로 주므로 서버 변경 없이 딸려온다.
    //   HQ 다이얼로그가 "지금 켜져 있나"를 보여주는 데 쓰고, van_gave_up 은 자동 복구를 포기한
    //   상태(사람이 가야 함)라 목록 위 스트립으로 띄운다.
    #[serde(rename = "firewallControl")]
    firewall_control: Option<bool>,
    // 방화벽이 지금 실제로 켜져 있나(에이전트 보고). 관제 스위치(firewall_control)와는 별개다 —
    //   스위치만 보고 "켬"이라 띄웠더니 실제로 꺼졌는지 알 길이 없었다(2026-10-01 Chang "가짜잖아").
    #[serde(rename = "firewallEnabled")]
    firewall_enabled: Option<bool>,
    // 방화벽을 끄지 못하고 있는 이유(마이그 060) — timeout / exitN / spawn / wait. 켜져 있는데 이게
    //   있으면 "해제 대기"가 아니라 "해제 실패"다(2026-10-20 테스트1·샵단란주점).
    #[serde(rename = "firewallDisarmError")]
    firewall_disarm_error: Option<String>,
    // 접속 서버 답장을 못 받는 상태의 시작 시각(마이그 055, ISO). 있으면 hbbs 가 "온라인"이라 해도
    //   원격 요청이 그 PC 에 닿지 않는다. 꺼진 PC 의 옛 값에 속지 않도록 마지막 보고 시각을 같이 넘긴다.
    #[serde(rename = "rzNoreplySince")]
    rz_noreply_since: Option<String>,
    #[serde(rename = "lastHeartbeatAt")]
    last_heartbeat_at: Option<String>,
    #[serde(rename = "vanWatch")]
    van_watch: Option<String>,
    #[serde(rename = "vanOk")]
    van_ok: Option<bool>,
    #[serde(rename = "vanGaveUp")]
    van_gave_up: Option<bool>,
    #[serde(rename = "vanMissing")]
    van_missing: Option<bool>,
    // 공유기가 열어 준 바깥 주소(마이그041) "ip:port". 켠 거래처에만 값이 있다.
    #[serde(rename = "upnpEndpoint")]
    upnp_endpoint: Option<String>,
    // 폴더(마이그 026) — 패널이 folder join 으로 준다(folderName). HQ 가 device_group_name 으로
    //   받아 같은 매장 여러 POS 를 폴더로 묶는다(peers_view 그룹 헤더). 미배정이면 None.
    #[serde(rename = "folderName")]
    folder_name: Option<String>,
    // 예약원격 창(마이그048) — 지금 열려 있는 창의 종료 시각(ISO 문자열). 없으면 닫힘.
    //   ★거래처가 하트비트로 올린 값이라 최대 10분 늦다. 그래도 이게 유일하게 "누가 걸었든"
    //   다 아는 출처다 — HQ 자기 기억만 믿으면 다른 기사가 건 예약을 통째로 놓친다.
    #[serde(rename = "schedOpenUntil")]
    sched_open_until: Option<String>,
    // 대리점이 [취소] 를 눌러 큐에 넣은 시각. 값이 있으면 "취소 요청함"으로 보여준다 —
    //   실제로 닫히는 건 거래처가 다음 하트비트에 명령을 받은 뒤다.
    #[serde(rename = "schedCloseRequestedAt")]
    sched_close_requested_at: Option<String>,
}

#[derive(Debug, Deserialize)]
struct FavoriteRow {
    // 2026-05-27 개편으로 remote_id 가 primary. customer 는 orphan(customers 미등록 머신)이면 None.
    #[serde(rename = "remoteId")]
    remote_id: String,
    customer: Option<CustomerRow>,
}

#[derive(Debug, Deserialize)]
struct FavoritesResponse {
    favorites: Vec<FavoriteRow>,
}

// remote_id → customer UUID. 즐겨찾기 토글에 필요. customers/favorites fetch 때 갱신.
static REMOTE_TO_UUID: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

// 내 즐겨찾기 remote_id 집합 — UI 가 동기로 fav 상태를 빠르게 표시. favorites fetch 때 갱신.
static MY_FAV_REMOTE_IDS: Mutex<Option<std::collections::HashSet<String>>> = Mutex::new(None);

// remote_id → 거래처명. 최근 세션 탭이 숫자 ID 대신 거래처명을 보이게 하는 용도
// (main_load_recent_peers 가 peer.alias 를 이 값으로 덮는다). customers·favorites 양쪽에서
// merge 로 채워 패널 rename 이 즐겨찾기 refresh 에도 살아 반영되게 한다.
static REMOTE_TO_NAME: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn update_remote_to_uuid(rows: &[&CustomerRow]) {
    let mut map = HashMap::new();
    for c in rows {
        if let Some(rid) = c.remote_id.as_ref() {
            if !rid.is_empty() {
                map.insert(rid.clone(), c.id.clone());
            }
        }
    }
    *REMOTE_TO_UUID.lock().unwrap() = Some(map);
}

fn remote_to_uuid(remote_id: &str) -> Option<String> {
    REMOTE_TO_UUID
        .lock()
        .ok()
        .and_then(|g| g.as_ref()?.get(remote_id).cloned())
}

/// REMOTE_TO_NAME 에 거래처명 merge. customers(전체)·favorites(부분) 양쪽에서 부르므로
/// replace 가 아닌 merge — favorites 가 전체 캐시를 부분집합으로 깎아먹지 않게. 같은 remote_id 는
/// 최신 이름으로 덮어 패널 rename 을 반영.
fn merge_remote_names(rows: &[&CustomerRow]) {
    if let Ok(mut guard) = REMOTE_TO_NAME.lock() {
        let map = guard.get_or_insert_with(HashMap::new);
        for c in rows {
            if let Some(rid) = c.remote_id.as_ref() {
                if !rid.is_empty() && !c.name.trim().is_empty() {
                    map.insert(rid.clone(), c.name.clone());
                }
            }
        }
    }
}

/// remote_id → 거래처명. 최근 세션 카드가 ID 대신 이름을 표시할 때 조회.
pub fn get_remote_name(remote_id: &str) -> Option<String> {
    REMOTE_TO_NAME
        .lock()
        .ok()
        .and_then(|g| g.as_ref()?.get(remote_id).cloned())
}

/// 열려 있는 원격 세션의 별칭(탭 이름)을 패널 상호에 맞춘다.
///
/// 탭 이름은 원격을 여는 순간 한 번 정해진다(Dart `_syncPeerAliasFromPanel`). 설치 직후처럼
/// 패널 등록보다 원격을 먼저 열면 그때는 상호가 없어 탭이 "ID@컴퓨터이름"으로 붙고, 그 뒤에
/// 등록돼도 세션이 열려 있는 동안은 그대로였다(2026-12-19 — 13:58 원격, 13:59 등록).
/// 그래서 거래처 목록을 새로 받을 때마다(메인 창 1분 타이머·수동 새로 고침) 열린 세션만 골라
/// 패널 이름과 다르면 별칭을 고쳐 적고, 원격 창들에 `cr_peer_alias` 로 알린다. 규칙은 연결 때와
/// 같다 — 패널 이름이 이긴다.
///
/// 열린 세션만 보는 이유: 한 번도 붙지 않은 기기의 peer 설정을 쓰면 파일이 새로 생겨 그 기기가
/// 최근 세션에 나타난다. 이름이 같으면 아무것도 쓰지 않으므로 디스크 쓰기는 이름이 바뀐 그
/// 한 번뿐이다.
///
/// 디스크만 고치면 안 된다: 세션은 접속 때 읽은 설정 사본을 들고 있고, 일부 토글은 그 사본을
/// 통째로 저장한다(`client.rs` `toggle_option` 의 마지막 갈래). 그 순간 옛 별칭으로 되돌아가
/// 탭이 다시 ID 로 보였다가 다음 새로 고침에 돌아오기를 반복하므로 세션 사본도 같이 고친다.
fn sync_open_session_aliases() {
    let sessions = crate::flutter::sessions::get_sessions();
    let mut ids: Vec<String> = sessions
        .iter()
        .map(|s| s.lc.read().unwrap().get_id().to_owned())
        .collect();
    ids.sort();
    ids.dedup();
    for id in ids {
        let Some(name) = get_remote_name(&id) else {
            continue;
        };
        let name = name.trim().to_owned();
        if name.is_empty() {
            continue;
        }
        let config = hbb_common::config::PeerConfig::load(&id);
        // 한 번도 연결된 적 없는 기기(기기 정보 platform 이 빈 기록)는 건너뛴다. 상류는 최근 세션을
        // 읽을 때마다 그런 기록 파일을 지우므로(hbb_common `PeerConfig::peers`), 여기서 쓰면 새로
        // 고침마다 쓰고 지우기를 되풀이한다(2026-12-19 시험 — 없는 ID 로 연 탭). 첫 연결이
        // 수락되면 기기 정보가 채워지므로 그다음 새로 고침에 맞춰진다.
        if config.info.platform.is_empty() {
            continue;
        }
        let current = config.options.get("alias").cloned().unwrap_or_default();
        if current == name {
            continue;
        }
        for s in sessions
            .iter()
            .filter(|s| s.lc.read().unwrap().get_id() == id)
        {
            s.set_option("alias".to_owned(), name.clone());
        }
        // 세션 사본이 이미 같은 이름이면 위 호출은 디스크를 건너뛴다 — 디스크는 여기서 확정한다.
        crate::ui_interface::set_peer_option(id.clone(), "alias".to_owned(), name.clone());
        crate::flutter_ffi::main_broadcast_message(&HashMap::from([
            ("name", "cr_peer_alias"),
            ("id", id.as_str()),
            ("alias", name.as_str()),
        ]));
        log::info!("열린 세션 {} 의 탭 이름을 패널 상호로 맞춤", id);
    }
}

#[derive(Debug, Deserialize)]
struct CustomersResponse {
    customers: Vec<CustomerRow>,
}

/// http_request_sync 응답 wrapper — raw body 를 {"status_code":..,"body":"<json string>"} 로 감싼다.
#[derive(Debug, Deserialize)]
struct HttpWrapper {
    #[serde(default)]
    status_code: u16,
    body: String,
}

/// CustomerRow → Flutter Peer JSON 한 행.
/// remoteId→id(없으면 skip) / name→alias / contactName→hostname / notes→note.
fn customer_to_peer_json(c: &CustomerRow, with_marker: bool) -> Option<serde_json::Value> {
    let id = c.remote_id.clone()?;
    if id.trim().is_empty() {
        return None;
    }
    let empty_tags: Vec<String> = Vec::new();
    let is_pending = c.enroll_status.as_deref() == Some("pending");
    let is_unassigned = c.assigned_user_id.as_deref().unwrap_or("").trim().is_empty();
    // 별칭 앞에 마커를 붙여 카드 렌더 손 안 대고 시각 구분: pending ⏳ / 미배정 신규 🆕.
    // '전체 거래처' 탭(with_marker=true)에서만 — 즐겨찾기/최근 탭엔 노이즈라 raw 이름.
    // 누군가 먼저 즐겨찾기로 차지(claim)하면 assigned 되어 다음 fetch 때 전 HQ 에서 마커가 사라진다.
    let alias = if with_marker && is_pending {
        format!("⏳ {}", c.name)
    } else if with_marker && is_unassigned {
        format!("🆕 {}", c.name)
    } else {
        c.name.clone()
    };
    Some(serde_json::json!({
        "id": id,
        "hash": "",
        "password": "",
        "username": "",
        "hostname": c.contact_name.clone().or_else(|| c.address.clone()).unwrap_or_default(),
        // 거래처는 99% Windows POS/키오스크. platform 이 비면 UI 가 OS 아이콘 자리에 회색
        // 사각형을 그려서 그냥 "Windows" 로 박는다. 다른 OS 거래처가 생기면 DB 에 platform
        // 컬럼 추가하고 여기서 매핑.
        "platform": "Windows",
        "alias": alias,
        "tags": empty_tags,
        "forceAlwaysRelay": "false",
        "rdpPort": "",
        "rdpUsername": "",
        "loginName": "",
        // 폴더명(마이그 026) — peers_view 가 이 값이 같은 peer 들을 한 폴더로 묶는다.
        "device_group_name": c.folder_name.clone().unwrap_or_default(),
        "note": c.notes.clone().unwrap_or_default(),
        "same_server": serde_json::Value::Null,
        // Flutter Peer.enrollStatus 로 흘러가 마스터 확정 버튼 게이트(pending 만 노출)에 쓰임.
        "enrollStatus": c.enroll_status.clone().unwrap_or_default(),
        // Flutter Peer.arch(내부 진단) + os/osBits(표시) — 카드에 "Win7 · 64비트" 배지로.
        "arch": c.arch.clone().unwrap_or_default(),
        "os": c.os.clone().unwrap_or_default(),
        "osBits": c.os_bits.clone().unwrap_or_default(),
        // 예약원격 창(048) — 우클릭 메뉴가 [예약원격] 과 [예약원격 취소] 중 무엇을 낼지 정한다.
        "schedOpenUntil": c.sched_open_until.clone().unwrap_or_default(),
        "schedCloseRequestedAt": c.sched_close_requested_at.clone().unwrap_or_default(),
        // 디스크 관제(마이그024) — bytes 문자열(빈값=미보고). Peer.diskFree 등으로 흘러가
        // 카드 "여유 N GB" 경고 배지 + [디스크 정리] 메뉴 게이트에 쓰인다.
        "diskTotal": c.disk_total_bytes.map(|v| v.to_string()).unwrap_or_default(),
        "diskFree": c.disk_free_bytes.map(|v| v.to_string()).unwrap_or_default(),
        "tempBytes": c.temp_bytes.map(|v| v.to_string()).unwrap_or_default(),
        // 관제 상태(마이그028/036) — Peer 의 다른 필드처럼 문자열로 넘긴다.
        //   vanOk 만 3값이다: 'Y'=데몬 정상, 'N'=멈춤, ''=아직 보고 전(방금 켰거나 구버전 에이전트).
        "firewallControl": if c.firewall_control.unwrap_or(false) { "Y" } else { "" },
        // 'Y'=방화벽 켜져 있음, 'N'=꺼져 있음, ''=미보고.
        "firewallEnabled": match c.firewall_enabled {
            Some(true) => "Y",
            Some(false) => "N",
            None => "",
        },
        "firewallDisarmError": c.firewall_disarm_error.clone().unwrap_or_default(),
        "rzNoReplySince": c.rz_noreply_since.clone().unwrap_or_default(),
        "lastHeartbeatAt": c.last_heartbeat_at.clone().unwrap_or_default(),
        "vanWatch": c.van_watch.clone().unwrap_or_default(),
        "vanOk": match c.van_ok {
            Some(true) => "Y",
            Some(false) => "N",
            None => "",
        },
        "vanGaveUp": if c.van_gave_up.unwrap_or(false) { "Y" } else { "" },
        // 데몬이 그 기기에 없음(037) — 같은 빨강으로 묶으면 없는 고장을 고치러 나간다.
        "vanMissing": if c.van_missing.unwrap_or(false) { "Y" } else { "" },
    }))
}

/// 거래처 ID → 공유기가 열어 준 바깥 주소. 접속할 때 후보 하나를 더 얹는 데 쓴다.
///   ★목록을 받을 때 채워 두는 이유: 접속 시점에 서버를 다시 부르면 그만큼 늦어지고,
///   패널이 잠깐 죽어도 직전 목록으로 계속 시도할 수 있다.
static UPNP_ENDPOINTS: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

pub fn remember_upnp_endpoints(rows: &[&CustomerRow]) {
    let mut m = HashMap::new();
    for c in rows {
        if let (Some(id), Some(ep)) = (c.remote_id.as_ref(), c.upnp_endpoint.as_ref()) {
            if !ep.is_empty() {
                m.insert(id.clone(), ep.clone());
            }
        }
    }
    *UPNP_ENDPOINTS.lock().unwrap() = Some(m);
}

/// 이 거래처에 열린 문이 있으면 그 주소. 없으면 빈 문자열.
pub fn upnp_endpoint_of(remote_id: &str) -> String {
    UPNP_ENDPOINTS
        .lock()
        .unwrap()
        .as_ref()
        .and_then(|m| m.get(remote_id).cloned())
        .unwrap_or_default()
}

/// customers 미등록 머신(orphan)용 placeholder peer — remote_id 만, 별칭/메모는 빈 값.
/// 2026-05-27 옵션 B+ 본사 PC(HQ workstation 등) 즐겨찾기 지원용.
fn orphan_peer_json(remote_id: &str) -> serde_json::Value {
    let empty_tags: Vec<String> = Vec::new();
    // orphan 즐겨찾기는 서버에 이름이 없어 탭에 ID 만 떴었다. 이 기기에 로컬 별칭(우클릭
    // 이름변경 → set_peer_option id "alias")이 있으면 폴백으로 채워, 한 기기 안에서 최근세션
    // 표시('내 맥미니' 등)와 즐겨찾기 표시를 맞춘다.
    // (별칭은 로컬 저장이라 안 붙인 다른 기기에선 여전히 ID. 서버 동기화는 별도 과제.)
    let alias = hbb_common::config::PeerConfig::load(remote_id)
        .options
        .get("alias")
        .cloned()
        .unwrap_or_default();
    serde_json::json!({
        "id": remote_id,
        "hash": "",
        "password": "",
        "username": "",
        "hostname": "",
        "platform": "Windows",
        "alias": alias,
        "tags": empty_tags,
        "forceAlwaysRelay": "false",
        "rdpPort": "",
        "rdpUsername": "",
        "loginName": "",
        "device_group_name": "",
        "note": "",
        "same_server": serde_json::Value::Null,
    })
}

fn push_event(name: &str, peers_json: String) {
    let data = HashMap::from([("name", name.to_owned()), ("peers", peers_json)]);
    let _ = crate::flutter::push_global_event(
        crate::flutter::APP_TYPE_MAIN,
        serde_json::ser::to_string(&data).unwrap_or_default(),
    );
}

/// 인증된 GET. wrapper 까지 풀어서 inner JSON 을 돌려준다.
fn authed_get(url: String) -> Result<String, String> {
    let token = chainremote_auth::get_token();
    if token.is_empty() {
        return Err("토큰 없음".to_owned());
    }
    let header = format!(r#"{{"Authorization":"Bearer {}"}}"#, token.replace('"', ""));
    let raw = crate::http_request_sync(url, "GET".to_owned(), None, header)
        .map_err(|e| e.to_string())?;
    Ok(unwrap_body(raw))
}

/// 인증된 POST. body 는 JSON string.
/// post_request_status_sync 로 HTTP 상태코드까지 확인 — 2xx 아니면 서버가 도달 가능해도
/// (예: 401/400/500) 명확히 Err 로 취급한다. post_request_sync 는 상태코드를 버리고
/// 무조건 Ok(text) 를 반환해 즐겨찾기 실패가 "성공"으로 오인되는 사고가 있었다.
fn authed_post(url: String, body: String) -> Result<String, String> {
    let token = chainremote_auth::get_token();
    if token.is_empty() {
        return Err("토큰 없음".to_owned());
    }
    // post_request_status_sync 도 헤더를 단순 split — Authorization 한 줄만 박는다.
    let header = format!("Authorization: Bearer {}", token);
    match crate::post_request_status_sync(url, body, &header) {
        // post_request_http 는 raw body 텍스트를 그대로 준다(http_request_sync 의
        // {"status_code":..,"body":..} wrapper 와 다른 포맷) — unwrap_body 불필요.
        Ok((status, text)) if (200..300).contains(&status) => Ok(text),
        Ok((status, text)) => Err(format!("HTTP {}: {:.300}", status, text)),
        Err(e) => Err(e.to_string()),
    }
}

/// 인증된 DELETE — post_request_sync 는 POST 전용이라 http_request_sync 를 쓴다.
/// wrapper 의 status_code 확인 필수 — 안 그러면 401/404 도 "성공"으로 오인된다(add_favorite 와 동일 사고).
fn authed_delete(url: String) -> Result<String, String> {
    let token = chainremote_auth::get_token();
    if token.is_empty() {
        return Err("토큰 없음".to_owned());
    }
    let header = format!(r#"{{"Authorization":"Bearer {}"}}"#, token.replace('"', ""));
    let raw = crate::http_request_sync(url, "DELETE".to_owned(), None, header)
        .map_err(|e| e.to_string())?;
    match serde_json::from_str::<HttpWrapper>(&raw) {
        Ok(w) if (200..300).contains(&w.status_code) => Ok(w.body),
        Ok(w) => Err(format!("HTTP {}: {:.300}", w.status_code, w.body)),
        // wrapper 파싱 실패 — status_code 를 모르니 기존처럼 raw 를 성공으로 통과시킨다
        // (신규 회귀 방지: 최소 변경 원칙, 이 케이스는 원래도 발생 안 하던 경로).
        Err(_) => Ok(raw),
    }
}

fn unwrap_body(raw: String) -> String {
    serde_json::from_str::<HttpWrapper>(&raw)
        .map(|w| w.body)
        .unwrap_or(raw)
}

/// GET /api/customers → remote_id→uuid 매핑 캐시 갱신 + "전체 거래처" 탭 push.
/// 매핑은 즐겨찾기 추가 시 remote_id→uuid 변환 + 최근세션 이름 덮어쓰기에 쓴다.
/// "load_all_customers" 이벤트로 테넌트 전체(pending 포함)를 push → HQ '전체 거래처'
/// 탭(allCustomersPeersModel)에 뜬다. 어느 직원이 등록했든 다 보인다.
/// remote_id → 무인접속 비밀번호. 패널이 준 값을 **메모리에만** 들고 있는다.
///
/// ★디스크에 안 쓴다. 이건 그 거래처 PC 의 문을 여는 값이라, 남겨 두면 HQ 를 쓰는 모든
///   PC 에 평문이 흩어진다. 로그인할 때마다 목록과 함께 다시 받으므로 남길 이유도 없다.
///   (peer 설정에 미리 박는 길은 애초에 불가능하다 — 저장 형태가 평문이 아니라
///   SHA256(평문+상대 salt) 이고 그 salt 는 접속 핸드셰이크에서만 온다.)
static UNATTENDED_PW: std::sync::Mutex<Option<std::collections::HashMap<String, String>>> =
    std::sync::Mutex::new(None);

/// 이 기기의 무인접속 비밀번호. 없으면 None.
///
/// 쓰는 곳은 `flutter.rs::session_add` 한 곳뿐이다. 거기가 모든 접속 경로(더블클릭·즐겨찾기·
/// 최근세션·ID 직접입력·파일전송)가 지나는 유일한 관문이라, 한 자리만 고치면 전부 덮인다.
pub fn unattended_password(remote_id: &str) -> Option<String> {
    let key = remote_id.trim().to_uppercase();
    UNATTENDED_PW
        .lock()
        .ok()?
        .as_ref()?
        .get(&key)
        .filter(|v| !v.is_empty())
        .cloned()
}

fn remember_unattended_passwords(rows: &[&CustomerRow]) {
    let mut map = std::collections::HashMap::new();
    for c in rows {
        if let (Some(id), Some(pw)) = (c.remote_id.as_ref(), c.unattended_password.as_ref()) {
            if !id.trim().is_empty() && !pw.is_empty() {
                map.insert(id.trim().to_uppercase(), pw.clone());
            }
        }
    }
    // ★값은 로그에 안 남긴다. 몇 대에 걸렸는지만 남긴다.
    if !map.is_empty() {
        log::info!("[chainremote_unattended] 무인접속 비밀번호 {}대 수신", map.len());
    }
    if let Ok(mut g) = UNATTENDED_PW.lock() {
        *g = Some(map);
    }
}

fn fetch_customers_blocking() -> bool {
    let url = format!("{}/api/customers", chainremote_auth::api_base());
    match authed_get(url) {
        Ok(inner) => match serde_json::from_str::<CustomersResponse>(&inner) {
            Ok(resp) => {
                let rows: Vec<&CustomerRow> = resp.customers.iter().collect();
                update_remote_to_uuid(&rows);
                remember_unattended_passwords(&rows);
                remember_upnp_endpoints(&rows);
                merge_remote_names(&rows);
                sync_open_session_aliases();
                // "전체 거래처" 탭 — remote_id 있는 거래처 전부(pending 포함)를 peer 로 push.
                let peers: Vec<_> = resp
                    .customers
                    .iter()
                    .filter_map(|c| customer_to_peer_json(c, true)) // 전체 거래처 = 마커 표시
                    .collect();
                let json = serde_json::ser::to_string(&peers).unwrap_or_default();
                push_event("load_all_customers", json);
                // REMOTE_TO_NAME 갱신 후 최근세션을 재푸시해야 패널에서 고친 거래처명이 HQ
                // 새로고침(또는 재로그인) 시 최근세션 탭에 반영된다. main_load_recent_peers 가
                // peer.alias 를 이 매핑으로 덮으므로, 재푸시 안 하면 화면이 그대로다.
                crate::flutter_ffi::main_load_recent_peers();
                true
            }
            Err(e) => {
                log::warn!("ChainRemote customers 파싱 실패: {} ({:.200})", e, inner);
                false
            }
        },
        Err(e) => {
            log::warn!("ChainRemote /api/customers 실패: {}", e);
            false
        }
    }
}

/// GET /api/me/favorites → "load_fav_peers" push + 내 즐겨찾기 remote_id 집합 캐시 갱신.
fn fetch_favorites_blocking() -> bool {
    let url = format!("{}/api/me/favorites", chainremote_auth::api_base());
    match authed_get(url) {
        Ok(inner) => match serde_json::from_str::<FavoritesResponse>(&inner) {
            Ok(resp) => {
                // remote_id 가 primary (orphan 포함).
                let mut fav_remote_ids = std::collections::HashSet::new();
                for f in &resp.favorites {
                    if !f.remote_id.is_empty() {
                        fav_remote_ids.insert(f.remote_id.clone());
                    }
                }
                *MY_FAV_REMOTE_IDS.lock().unwrap() = Some(fav_remote_ids);

                // customer 정보가 붙은 항목만 uuid 매핑에 사용.
                let mapped_customers: Vec<&CustomerRow> = resp
                    .favorites
                    .iter()
                    .filter_map(|f| f.customer.as_ref())
                    .collect();
                update_remote_to_uuid(&mapped_customers);
                remember_upnp_endpoints(&mapped_customers);
                merge_remote_names(&mapped_customers);
                sync_open_session_aliases();

                // customer 정보 있으면 그대로, orphan 은 remote_id 만으로 placeholder.
                let peers: Vec<_> = resp
                    .favorites
                    .iter()
                    .filter_map(|f| match &f.customer {
                        Some(c) => customer_to_peer_json(c, false), // 즐겨찾기 = 마커 없는 raw 이름
                        None => Some(orphan_peer_json(&f.remote_id)),
                    })
                    .collect();
                let json = serde_json::ser::to_string(&peers).unwrap_or_default();
                push_event("load_fav_peers", json);
                true
            }
            Err(e) => {
                // 파싱 실패해도 화면은 안 비운다(마지막 정상 목록 유지). 옛 코드는 여기서
                // push_empty 로 즐겨찾기를 지웠고, 그 탓에 패널 일시장애(재배포/네트워크 블립)에
                // 즐겨찾기가 통째로 증발했다. (거래처 fetch 는 원래 안 지웠음.)
                log::warn!("ChainRemote favorites 파싱 실패(목록 유지): {} ({:.200})", e, inner);
                false
            }
        },
        Err(e) => {
            // 위와 동일 — fetch 실패해도 마지막 목록 유지. 워밍 재시도가 복구한다.
            log::warn!("ChainRemote /api/me/favorites 실패(목록 유지): {}", e);
            false
        }
    }
}

/// 즐겨찾기 추가 (POST). 2026-05-27 개편으로 remote_id 만 보내고 customer_id 매칭은 서버가.
/// customers 에 없는 머신(HQ workstation, 옵션 B+ 본사 PC)도 orphan 으로 즐겨찾기 가능.
fn add_favorite_blocking(remote_id: String) -> bool {
    let url = format!("{}/api/me/favorites", chainremote_auth::api_base());
    // 이 기기가 아는 원격 hostname(PeerConfig.info.hostname) + 로컬 별칭(우클릭 이름변경 →
    // options["alias"], orphan_peer_json 과 같은 출처)을 함께 보내 → 패널 "신규 거래처 후보"가
    // remote_id 뿐 아니라 이름으로 식별되고 "추가" 시 상호가 프리필된다.
    // (둘 다 빈 값이어도 서버가 alias→hostname→placeholder 로 폴백. FFI/브리지는 안 건드림.)
    let pc = hbb_common::config::PeerConfig::load(&remote_id);
    let hostname = pc.info.hostname.clone();
    let alias = pc.options.get("alias").cloned().unwrap_or_default();
    let body = serde_json::json!({
        "remoteId": remote_id,
        "hostname": hostname,
        "alias": alias,
    })
    .to_string();
    match authed_post(url, body) {
        Ok(_) => {
            // 캐시 즉시 반영 → 다음 read 부터 정확.
            if let Ok(mut g) = MY_FAV_REMOTE_IDS.lock() {
                if g.is_none() {
                    *g = Some(std::collections::HashSet::new());
                }
                if let Some(s) = g.as_mut() {
                    s.insert(remote_id);
                }
            }
            // 서버 반영 후 즐겨찾기 탭 재푸시 → 앱 홈 즉시 갱신.
            fetch_favorites_blocking();
            true
        }
        Err(e) => {
            log::warn!("ChainRemote add_favorite 실패: {}", e);
            false
        }
    }
}

/// 즐겨찾기 제거 (DELETE). 2026-05-27 개편으로 remote_id 직접 사용(customer_id 매핑 불필요).
fn remove_favorite_blocking(remote_id: String) -> bool {
    let url = format!(
        "{}/api/me/favorites/{}",
        chainremote_auth::api_base(),
        remote_id
    );
    match authed_delete(url) {
        Ok(_) => {
            if let Ok(mut g) = MY_FAV_REMOTE_IDS.lock() {
                if let Some(s) = g.as_mut() {
                    s.remove(&remote_id);
                }
            }
            // 서버 반영 후 즐겨찾기 탭 재푸시 → 앱 홈 즉시 갱신.
            fetch_favorites_blocking();
            true
        }
        Err(e) => {
            log::warn!("ChainRemote remove_favorite 실패: {}", e);
            false
        }
    }
}

/// 캐시된 내 즐겨찾기 remote_id 목록 — UI sync 호출용.
/// 아직 캐시가 비었으면 빈 리스트(background fetch 가 채울 때까지).
pub fn get_my_favorite_remote_ids() -> Vec<String> {
    MY_FAV_REMOTE_IDS
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|s| s.iter().cloned().collect()))
        .unwrap_or_default()
}

/// 워밍 재시도 — 패널 일시장애(재배포/네트워크 블립/응답지연)에 목록이 안 채워지는 걸 막는다.
/// fetch 실패는 화면을 안 비우므로(마지막 목록 유지) 여기서 백그라운드로 재시도해 패널이 살아나면
/// 자동으로 다시 채운다. 성공 즉시 종료. 최대 10회×5s(~45s, 재배포 다운타임 커버) 후 포기 —
/// 그래도 목록은 유지되고 사용자가 새로고침/재로그인으로 강제 워밍 가능.
fn spawn_warm_with_retry(name: &'static str, f: fn() -> bool) {
    std::thread::spawn(move || {
        for attempt in 0..10u32 {
            if f() {
                // 되살아났다 = 화면에 띄워 둔 경고를 거둔다.
                push_event("cr_data_error", String::new());
                return;
            }
            if attempt < 9 {
                std::thread::sleep(std::time::Duration::from_secs(5));
            }
        }
        log::warn!(
            "ChainRemote {} 워밍 10회 재시도 모두 실패 — 마지막 목록 유지(새로고침/재로그인으로 복구)",
            name
        );
        // ★로그만 남기고 끝내지 않는다(2026-08-16 감사 A5). 여태 패널 API 가 완전히 죽어도
        //   HQ 는 조용히 빈 목록을 보여 줬다 — "거래처가 0곳"과 "패널에 못 붙었다"가 화면에서
        //   똑같이 생겼다는 뜻이다. 앞은 아무 일도 없는 것이고 뒤는 당장 손봐야 하는 사고인데,
        //   구분이 안 되니 사람이 알 방법이 없었다. 목록 대신 이유를 보여 준다.
        push_event("cr_data_error", name.to_owned());
    });
}

/// FFI 진입점 — thread spawn 으로 UI 안 막는다.
pub fn spawn_load_customers() {
    spawn_warm_with_retry("customers", fetch_customers_blocking);
}

pub fn spawn_load_favorites() {
    spawn_warm_with_retry("favorites", fetch_favorites_blocking);
}

pub fn spawn_add_favorite(remote_id: String) {
    std::thread::spawn(move || {
        add_favorite_blocking(remote_id);
    });
}

/// FFI sync 진입점 — 결과 토스트를 정확히 띄우려 UI thread 가 결과를 기다린다.
pub fn add_favorite_blocking_pub(remote_id: String) -> bool {
    add_favorite_blocking(remote_id)
}

pub fn remove_favorite_blocking_pub(remote_id: String) -> bool {
    remove_favorite_blocking(remote_id)
}

/// 자가등록 후보 거래처 확정 — POST /api/customers/confirm.
/// 마스터(owner) 전용 강제는 서버(requireOwner)가 담당하고, HQ UI 는 마스터에게만 버튼을
/// 노출한다(이중 방어). 성공 시 전체 거래처 재fetch → ⏳ 마커 사라지고 active 로 바뀜.
fn confirm_customer_blocking(remote_id: String) -> bool {
    let url = format!("{}/api/customers/confirm", chainremote_auth::api_base());
    let body = serde_json::json!({ "remoteId": remote_id }).to_string();
    match authed_post(url, body) {
        Ok(_) => {
            fetch_customers_blocking();
            true
        }
        Err(e) => {
            log::warn!("ChainRemote confirm_customer 실패: {}", e);
            false
        }
    }
}

pub fn confirm_customer_blocking_pub(remote_id: String) -> bool {
    confirm_customer_blocking(remote_id)
}

/// 예약원격 창 닫기 요청 — POST /api/customers/sched-close.
///
/// ★즉시 닫히지 않는다. 목록 화면에서는 그 거래처에 붙어 있지 않아 보낼 세션이 없고,
/// 패널에서 거래처로 가는 실시간 통로도 없다. 하트비트 응답에 실려 내려가므로 최대
/// 10분 걸린다. 호출부는 "닫혔다"가 아니라 "요청했다"로 말해야 한다 — 거래처 PC 가
/// 꺼져 있으면 명령은 켜질 때까지 기다리고, 그 사이 창은 그대로 열려 있다.
fn request_sched_close_blocking(remote_id: String) -> bool {
    let url = format!("{}/api/customers/sched-close", chainremote_auth::api_base());
    let body = serde_json::json!({ "remoteId": remote_id }).to_string();
    match authed_post(url, body) {
        Ok(_) => {
            // 목록을 다시 받아 "취소 요청함" 표시가 즉시 반영되게 한다.
            fetch_customers_blocking();
            true
        }
        Err(e) => {
            log::warn!("ChainRemote sched-close 실패: {}", e);
            false
        }
    }
}

/// 관리 패널을 **지금 로그인한 계정으로** 열 주소 — POST /api/auth/panel-ticket.
///
/// 종전엔 버튼이 패널 주소만 열었다. 인증을 안 넘기니 브라우저에 남아 있던 쿠키가 곧
/// 패널 계정이 됐고, 본사 앱이 A 로 로그인돼 있어도 패널은 B 로 열렸다. 권한이 새는 건
/// 아니지만(그 쿠키는 원래 브라우저 주인 것이다) 버튼이 "내 패널 열기" 로 읽히는데
/// 아니라는 게 문제다 — 직원 여럿이 한 PC 를 쓰면 남의 패널에 들어가 놓고 모른다.
///
/// 실패하면 빈 문자열. 호출부는 그때 평범한 패널 주소로 되돌아간다 — 티켓을 못 받았다고
/// 버튼이 죽으면, 잘 되던 것이 새 기능 때문에 망가지는 셈이다.
fn panel_ticket_url_blocking() -> String {
    let base = chainremote_auth::api_base();
    if base.is_empty() {
        return String::new();
    }
    let url = format!("{}/api/auth/panel-ticket", base);
    match authed_post(url, "{}".to_string()) {
        Ok(text) => serde_json::from_str::<serde_json::Value>(&text)
            .ok()
            .and_then(|v| v.get("ticket").and_then(|t| t.as_str().map(|x| x.to_owned())))
            .filter(|t| !t.is_empty())
            .map(|t| format!("{}/auth/ticket?t={}", base, t))
            .unwrap_or_default(),
        Err(e) => {
            log::warn!("ChainRemote panel-ticket 실패: {}", e);
            String::new()
        }
    }
}

/// FFI 진입점. 티켓을 못 받으면 빈 문자열 → 호출부가 평범한 패널 주소를 연다.
pub fn panel_ticket_url_blocking_pub() -> String {
    panel_ticket_url_blocking()
}

pub fn request_sched_close_blocking_pub(remote_id: String) -> bool {
    request_sched_close_blocking(remote_id)
}

// ── 지원세션(A/S 이력) 기록 — HQ 원격 시작/종료에서 호출(Phase 2). 서버가 거래처 대조 ─────────
//   ★모두 실패해도 원격 자체엔 무해(호출측이 try/catch·논블로킹). 인증은 authed_post 재사용.

// ── 직결/릴레이 관측(마이그038) ──────────────────────────────────────────────
//   릴레이는 화면·파일이 전부 우리 서버를 거쳐 그대로 트래픽 비용이 된다(10만 대 목표의 병목).
//   그런데 "릴레이가 몇 %인지"를 잰 적이 없다. 뷰어는 연결 수립 시 이미 direct 여부를 알고
//   있으므로(툴바에 표시하는 그 값), 그때 여기에 적어 두고 세션 시작 보고에 실어 보낸다.
//   ★FFI 시그니처를 안 건드리려고 이 우회를 쓴다 — 브리지 재생성은 위험 대비 이득이 없다.
static CONN_DIRECT: Mutex<Option<HashMap<String, bool>>> = Mutex::new(None);

/// 연결이 수립되며 direct 여부가 판명됐을 때 기록(client.rs update_direct 에서 호출).
pub fn note_conn_direct(peer_id: &str, direct: bool) {
    if let Ok(mut g) = CONN_DIRECT.lock() {
        g.get_or_insert_with(HashMap::new)
            .insert(peer_id.to_owned(), direct);
    }
}

/// 보고에 실을 값을 꺼낸다(한 번 쓰면 지운다 — 다음 세션에 옛 값이 새지 않게).
fn take_conn_direct(peer_id: &str) -> Option<bool> {
    CONN_DIRECT.lock().ok()?.as_mut()?.remove(peer_id)
}

/// 예약원격 창으로 통과한 접속 — 거래처가 알려 준 사실을 종료 보고까지 들고 있는다.
///   ★conn_direct 와 같은 구조다. 이걸 다트에 두면 안 된다 — 원격 창과 목록 창이 서로 다른
///   프로세스라 한쪽 전역이 다른 쪽에 안 보인다(2026-08-19 실측).
static SCHED_SESSION: Mutex<Option<HashMap<String, bool>>> = Mutex::new(None);

/// 거래처가 "이 접속은 창으로 통과했다"고 알려 왔다(io_loop 에서 호출).
pub fn note_sched_session(peer_id: &str) {
    if let Ok(mut g) = SCHED_SESSION.lock() {
        g.get_or_insert_with(HashMap::new)
            .insert(peer_id.to_owned(), true);
    }
}

/// 보고에 실을 값을 꺼낸다(한 번 쓰면 지운다 — 다음 세션에 옛 값이 새지 않게).
fn take_sched_session(peer_id: &str) -> Option<bool> {
    SCHED_SESSION.lock().ok()?.as_mut()?.remove(peer_id)
}

/// 세션ID → 거래처ID. 종료 보고는 세션ID만 받는데 direct 값은 거래처ID로 쌓이므로 이어 준다.
///   ★direct 는 세션이 시작된 *뒤*에 정해진다(원격 창이 뜬 시점엔 아직 연결 전) — 그래서
///   시작 보고엔 대개 안 실리고, 종료 보고에서 채워진다. 2026-08-11 실측으로 확인한 순서다.
static SID_TO_PEER: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn remember_session_peer(session_id: &str, peer_id: &str) {
    if let Ok(mut g) = SID_TO_PEER.lock() {
        g.get_or_insert_with(HashMap::new)
            .insert(session_id.to_owned(), peer_id.to_owned());
    }
}

fn take_session_peer(session_id: &str) -> Option<String> {
    SID_TO_PEER.lock().ok()?.as_mut()?.remove(session_id)
}

/// 원격 시작 시 세션 생성 — POST /api/sessions {remoteId}. 서버가 미등록/내부기기(is_internal)면
///   sessionId=null 로 스킵. 반환 = sessionId(스킵/실패/없음이면 빈 문자열 → 호출측이 기록 안 함).
fn session_start_blocking(remote_id: String) -> String {
    let url = format!("{}/api/sessions", chainremote_auth::api_base());
    let mut payload = serde_json::json!({ "remoteId": remote_id });
    // 아직 판명 전이면(경합) 그냥 빼고 보낸다 — 서버가 NULL 로 두므로 통계에서 제외될 뿐이다.
    if let Some(d) = take_conn_direct(&remote_id) {
        payload["connDirect"] = d.into();
    }
    let body = payload.to_string();
    match authed_post(url, body) {
        Ok(text) => {
            let sid = serde_json::from_str::<serde_json::Value>(&text)
                .ok()
                .and_then(|v| {
                    v.get("sessionId")
                        .and_then(|s| s.as_str().map(|x| x.to_owned()))
                })
                .unwrap_or_default();
            // 종료 보고 때 direct 값을 찾아 실으려면 이 짝이 필요하다.
            if !sid.is_empty() {
                remember_session_peer(&sid, &remote_id);
            }
            sid
        }
        Err(e) => {
            log::warn!("ChainRemote session_start 실패(원격은 무관): {}", e);
            String::new()
        }
    }
}

/// 원격 종료 시 기록 — POST /api/sessions/{id}/end. 필드 전부 선택적(빈값이면 안 보냄 = 기존 보존).
///   duration 은 서버 생성컬럼이 자동. session_id 비면 no-op.
fn session_end_blocking(
    session_id: String,
    categories: String,
    description: String,
    contact_name: String,
    resolution: String,
) -> bool {
    if session_id.trim().is_empty() {
        return false;
    }
    let url = format!(
        "{}/api/sessions/{}/end",
        chainremote_auth::api_base(),
        session_id
    );
    let mut obj = serde_json::Map::new();
    if !categories.trim().is_empty() {
        obj.insert("categories".into(), categories.into());
    }
    if !description.trim().is_empty() {
        obj.insert("description".into(), description.into());
    }
    if !contact_name.trim().is_empty() {
        obj.insert("contactName".into(), contact_name.into());
    }
    if !resolution.trim().is_empty() {
        obj.insert("resolution".into(), resolution.into());
    }
    // 직결/릴레이(마이그038) — 연결이 수립되며 정해진 값이라 여기서야 확정돼 있다.
    //   모달에서 내용을 나중에 저장하는 두 번째 호출엔 이미 소비돼 없으므로 안 실린다(서버가 보존).
    if let Some(peer) = take_session_peer(&session_id) {
        if let Some(d) = take_conn_direct(&peer) {
            obj.insert("connDirect".into(), d.into());
        }
        // 예약원격 창으로 들어간 접속인지 — 영구 비밀번호와 이 기능을 가르는 근거 중
        //   "기록이 남는다"를 실제로 채우는 값이다. 거짓일 때는 아예 안 싣는다(기본 false).
        if take_sched_session(&peer) == Some(true) {
            obj.insert("viaSchedWindow".into(), true.into());
        }
    }
    let body = serde_json::Value::Object(obj).to_string();
    match authed_post(url, body) {
        Ok(_) => true,
        Err(e) => {
            log::warn!("ChainRemote session_end 실패: {}", e);
            false
        }
    }
}

/// 짧은 오접속(<15초) 폐기 — POST /api/sessions/{id}/discard. 이력 노이즈 방지.
fn session_discard_blocking(session_id: String) -> bool {
    if session_id.trim().is_empty() {
        return false;
    }
    let url = format!(
        "{}/api/sessions/{}/discard",
        chainremote_auth::api_base(),
        session_id
    );
    match authed_post(url, "{}".to_owned()) {
        Ok(_) => true,
        Err(e) => {
            log::warn!("ChainRemote session_discard 실패: {}", e);
            false
        }
    }
}

pub fn session_start_blocking_pub(remote_id: String) -> String {
    session_start_blocking(remote_id)
}
pub fn session_end_blocking_pub(
    session_id: String,
    categories: String,
    description: String,
    contact_name: String,
    resolution: String,
) -> bool {
    session_end_blocking(session_id, categories, description, contact_name, resolution)
}
pub fn session_discard_blocking_pub(session_id: String) -> bool {
    session_discard_blocking(session_id)
}

/// HQ 어느 직원이든 거래처명 변경 → 패널 customer.name(진실 원천)에 기록 → 최근/즐겨찾기/패널/
/// 전 직원이 일관. payload 는 JSON {"remoteId","name"}(1-arg add_favorite 브리지 패턴 재사용).
/// 등록 거래처면 true.
fn rename_customer_blocking(payload: String) -> bool {
    let v: serde_json::Value = match serde_json::from_str(&payload) {
        Ok(v) => v,
        Err(e) => {
            log::warn!("ChainRemote rename payload 파싱 실패: {}", e);
            return false;
        }
    };
    let remote_id = v
        .get("remoteId")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    let name = v
        .get("name")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    if remote_id.is_empty() || name.is_empty() {
        return false;
    }
    let url = format!("{}/api/customers/rename", chainremote_auth::api_base());
    let body = serde_json::json!({ "remoteId": remote_id, "name": name }).to_string();
    match authed_post(url, body) {
        Ok(resp) => {
            let ok = serde_json::from_str::<serde_json::Value>(&resp)
                .ok()
                .and_then(|j| j.get("ok").and_then(|b| b.as_bool()))
                .unwrap_or(false);
            if ok {
                // 패널 반영됨 → 전 표면 재워밍(최근 overlay + 전체거래처 push + 즐겨찾기).
                // 재fetch 는 백그라운드 spawn 으로 돌려 UI 를 안 막고, POST 결과만 동기로 반환.
                std::thread::spawn(|| {
                    fetch_customers_blocking();
                    fetch_favorites_blocking();
                });
            }
            ok
        }
        Err(e) => {
            log::warn!("ChainRemote rename_customer 실패: {}", e);
            false
        }
    }
}

pub fn rename_customer_blocking_pub(payload: String) -> bool {
    rename_customer_blocking(payload)
}

pub fn spawn_remove_favorite(remote_id: String) {
    std::thread::spawn(move || {
        remove_favorite_blocking(remote_id);
    });
}
