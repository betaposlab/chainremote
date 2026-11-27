; 거래처 배포용 통합 인스톨러 (Inno Setup) — x64 + 32비트 자동 판별
; 빌드: 윈컴에서 ISCC.exe agent-installer.iss  (사전: build-all.ps1 → x64 / build-agent32.ps1 → x86 페이로드)
; 결과물: ChainRemote_Agent_Setup_v{version}.exe  (파일명 규약 유지 — 패널 푸시/release 파이프라인 무변경)
;
; 통합 동작 (2026-06-10, Chang 결정):
;   Inno 셋업 본체(stub)는 원래 32비트라 Win7 SP1 32비트부터 Win11 x64 까지 어디서든 실행된다.
;   두 페이로드를 모두 담고, 설치 시 "윈도우 버전" 기준으로 한쪽만 풀어서 설치한다(UseX64Payload):
;     - 64비트 AND Win8(6.2)+           → Flutter x64 빌드 (Rust 1.81, Win10+ API 사용)
;     - Win7(6.1 이하) 또는 32비트 OS   → Sciter i686 빌드 (Rust 1.75, Win7 호환. 64비트 Win7 은 WOW64 로 실행)
;   ★비트수만 보면 안 된다 (2026-07-11 월광식자재 사고): 64비트 Win7 에 x64 빌드를 깔면 GetHostNameW
;     (Win8+ API) 를 못 찾아 실행 실패한다. Win7 은 64비트여도 반드시 i686(Win7 호환) 페이로드.
;   덕분에 패널/업데이트 채널은 여전히 arch 를 구분할 필요가 없다 (한 파일을 아무 거래처에나 푸시 OK).
;
; Phase 1 분기: 거래처 빌드 = conn-type=incoming (..\custom-agent.txt → custom.txt, click-only override 포함).
; 본사 빌드는 hq-installer.iss (x64 전용) 로 따로 있다.
;
; 설치 순서 (두 아키텍처 동일):
;   1. 페이로드를 {tmp}\chainremote_payload 에 풀고 ChainRemote.exe --silent-install 실행
;      → install_me() 가 페이로드 폴더 전체(XCOPY /E — 32비트는 sciter.dll/custom.txt 동반)를
;        Program Files\ChainRemote 로 복사 + ChainRemote Service 등록 + 단축아이콘 생성
;   2. NAS 설정 toml 을 user + LocalService 두 경로에 배치 (보존 가드 포함)
;   3. 서비스 기동 + watchdog 예약작업 + 잔재 정리 + self-test
;
; ⚠ PowerShell 단계는 전부 PS 2.0 호환 문법 (Win7 기본 PS2: *>$null / -Raw / -Directory 금지).
;   PS5 에서도 동일 동작 — x64 경로도 이 문법으로 통일했다 (2026-06-10).

#define APP_NAME       "ChainRemote"
#define APP_VERSION    "1.4.170"
#define APP_PUBLISHER  "BetaposLab"
#define APP_URL        "https://betaposlab.com"
; x64: 윈컴 Flutter 빌드 출력 (build-all.ps1)
#define BUILD_DIR_X64  "C:\src\ChainRemote\flutter\build\windows\x64\runner\Release"
; x86: build-agent32.ps1 이 스테이징 (i686 ChainRemote.exe + sciter.dll + custom.txt)
#define BUILD_DIR_X86  "agent32-payload"

[Setup]
AppId={{8B6F7E2A-1D4C-4A3F-9E5B-3F2C1D7E8B4A}
AppName={#APP_NAME}
AppVersion={#APP_VERSION}
AppPublisher={#APP_PUBLISHER}
AppPublisherURL={#APP_URL}
DefaultDirName={commonpf}\ChainRemote
DefaultGroupName={#APP_NAME}
DisableDirPage=yes
DisableProgramGroupPage=yes
OutputDir=.
; 파일명에 버전 박기 — 옛/새 빌드 혼동 방지 + NAS URL 캐시 이슈 회피
OutputBaseFilename=ChainRemote_Agent_Setup_v{#APP_VERSION}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; 설치 마법사 첫 단계 = 사용 동의 페이지 (원격 수신 동의 + AGPL 고지. 파일은 UTF-8 BOM 필수 — 없으면 CP949 로 읽혀 한글이 깨진다).
; 자동 업데이트(/VERYSILENT)는 이 페이지를 안 띄운다 → 기존 푸시/업데이트 플로우 무영향.
LicenseFile=license-agent-ko.txt
PrivilegesRequired=admin
; 64비트 OS 는 64비트 설치 모드({commonpf}=C:\Program Files), 32비트 OS 는 자동으로 32비트 모드.
; 어느 쪽이든 {commonpf}\ChainRemote 이 install_me() 의 %ProgramFiles% 계산과 맞는다.
ArchitecturesInstallIn64BitMode=x64compatible
; Win7 이상만 허용 (XP/Vista 차단). 2026-06-17: 'sp1' 명시를 뺐다 — Win7 Enterprise K POS 일부가
;   실제로는 SP1 인데 Inno 의 SP 감지가 SP0 으로 떨어져 "Windows 버전 미지원" 으로 설치가 막혔다
;   (호환shim/POS이미지/에디션 quirk. Windows 자체는 SP1 로 표시). SP 요구는 런타임 동봉(app-local
;   UCRT/VC++)으로 대체되므로 major.minor(6.1)만 검사하면 진짜 SP1 머신이 안 막힌다. 비-SP1 은
;   실행 시 런타임 부재로 걸러진다(설치 진단 팝업으로 드러남).
MinVersion=6.1
; 자동 업데이트 호환성 — 기존 ChainRemote 프로세스 자동 종료/재시작
CloseApplications=yes
RestartApplications=yes
; ★언인스톨러를 {app} 밖으로 (2026-08-05 테스트1 실검증에서 발견) — 코어 --silent-install 은
;   설치 전에 rd /s /q 로 {app}(= 자기 설치 폴더)을 통째로 민다(windows.rs get_uninstall).
;   unins000.exe 가 거기 있으면 매 자동업데이트마다 증발 → 제어판 [제거]가 "이미 제거되었을 수
;   있습니다"로 즉사하고 아이콘도 깨진다. 코어가 안 건드리는 ProgramData 로 옮긴다.
;   기존 설치본도 다음 업데이트(Inno 업그레이드) 때 새 위치에 언인스톨러가 재생성돼 자가치유된다.
UninstallFilesDir={commonappdata}\ChainRemote\installer
UninstallDisplayIcon={commonappdata}\ChainRemote\chainremote.ico
UninstallDisplayName={#APP_NAME}
SetupIconFile=chainremote.ico

[Messages]
; "이 프로그램은 … Windows 버전을 지원하지 않습니다" — Inno 가 MinVersion(6.1) 미달일 때 내는 문구.
;   ★향우정(2026-09-07): Win7 SP1 인데도 이 메시지가 떠서 반나절을 잃었다. 낮에 설치가 실패한 뒤
;   그 파일에 XP 호환 모드가 걸렸고, 패널 다운로드 파일명이 버전까지 같아 새로 받아도 같은 경로에
;   떨어져 계층이 그대로 먹었다. 호환 모드는 OS 버전을 5.x 로 속이므로 Inno 는 정직하게 거부한다.
;   원문 그대로 두면 막다른 골목이라, 사람이 바로 풀 수 있는 처방을 메시지에 싣는다.
korean.WindowsVersionNotSupported=이 설치 파일은 Windows 7 이상에서 실행됩니다.%n%nWindows 7 이상인데 이 메시지가 뜬다면, 이 설치 파일에 "호환 모드"가 걸려 있는 것입니다 (예전에 설치가 실패한 뒤 Windows 가 기록해 두며, 같은 이름으로 다시 받은 파일에도 남습니다).%n%n설치 파일 우클릭 → 속성 → [호환성] 탭 → "호환 모드로 이 프로그램 실행" 체크 해제 → 적용 후 다시 실행해 주세요.
english.WindowsVersionNotSupported=This installer runs on Windows 7 or later.%n%nIf you are on Windows 7 or later and still see this, a compatibility mode is set on this file (Windows records it after a failed install, and it sticks to a re-downloaded file with the same name).%n%nRight-click the installer → Properties → Compatibility → uncheck "Run this program in compatibility mode" → Apply, then run it again.

[Languages]
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
; ── 아키텍처별 페이로드 (둘 다 패키지에 담기고, 설치 시 한쪽만 풀림) ──
Source: "{#BUILD_DIR_X64}\*"; DestDir: "{tmp}\chainremote_payload"; Check: UseX64Payload; Flags: deleteafterinstall ignoreversion recursesubdirs createallsubdirs
; x64 페이로드에도 custom.txt 동봉 — x86(build-agent32.ps1:108)과 대칭. install_me 의 XCOPY(/E,
;   windows.rs:1351)가 payload 폴더 전체를 "설치된 exe 옆"으로 복사하므로, 레지스트리 InstallLocation 이
;   옛 설치 잔재로 어긋나도(삼성공판장 사례) custom.txt 가 항상 서비스 exe 옆에 있어 is_incoming_only 가 보장된다.
;   (그동안 x64 는 1.5 의 하드코딩 {commonpf} 복사에만 의존해, 경로가 갈라지면 조용히 미적용되던 구조적 결함을 없앰. 2026-06-20)
Source: "..\custom-agent.txt"; DestDir: "{tmp}\chainremote_payload"; DestName: "custom.txt"; Check: UseX64Payload; Flags: deleteafterinstall ignoreversion
Source: "{#BUILD_DIR_X86}\*"; DestDir: "{tmp}\chainremote_payload"; Excludes: "BUILD_COMMIT.txt"; Check: UseX86Payload; Flags: deleteafterinstall ignoreversion recursesubdirs createallsubdirs

; 우리 toml — [Run] 단계에서 두 경로(user + LocalService)에 동시 배치
;   - RustDesk2-agent.toml   : Config2 (서버 + 옵션) — agent 전용 (approve-mode=click,
;                              영구비번 미사용). APP_NAME=ChainRemote 라 ChainRemote2.toml 이름으로 배치.
;   - RustDesk_default.toml  : UserDefaultConfig — 디스플레이/원격커서/음소거 등 기본값
Source: "RustDesk2-agent.toml";  DestDir: "{tmp}\chainremote_config"; DestName: "ChainRemote2.toml"; Flags: deleteafterinstall ignoreversion
Source: "RustDesk_default.toml"; DestDir: "{tmp}\chainremote_config"; DestName: "ChainRemote_default.toml"; Flags: deleteafterinstall ignoreversion

; Phase 1 분기 플래그 — 단일 원천은 루트 deploy/custom-agent.txt (override-settings approve-mode=click 포함).
; silent-install 이 {app} 을 클린업하므로 임시 폴더에 두고 [Run] 1.5 에서 절대 경로로 박는다.
; (32비트 페이로드엔 build-agent32.ps1 이 같은 파일을 동봉 — XCOPY 로도 들어간다. 이중 안전벨트.)
Source: "..\custom-agent.txt"; DestDir: "{tmp}\custom_payload"; DestName: "custom.txt"; Flags: deleteafterinstall ignoreversion

; per-tenant overlay 추출기 — 패널이 베이스 .exe 끝에 덧붙인 대리점 설정을 custom.txt 로 적용.
;   overlay 가 없으면(=자동업뎃은 늘 베이스다) 기존 설치본의 대리점 설정을 이어받는다.
;   그러지 않으면 업데이트 한 번에 enroll-key 와 unattended 가 번들 기본값으로 지워진다.
Source: "extract-enroll-overlay.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion
; 상호 입력 단계에서 "같은 상호가 이미 있는가"를 패널에 묻는 스크립트(2026-09-30). 마법사 단계에서
;   ExtractTemporaryFile 로 꺼내 쓴다 — [Run] 보다 앞이라 여기 두는 것만으로는 {tmp} 에 없다.
Source: "enroll-check.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion

; ChainRemote 단축아이콘·제어판 아이콘용 .ico — ProgramData 에 둔다.
;   {app} 은 코어 silent-install 이 매 업데이트마다 rd /s /q 로 밀어서 영구 보관이 안 된다
;   (여태 "영구 보관"이라 적혀 있었지만 실제론 업데이트마다 지워지고 있었다).
Source: "chainremote.ico"; DestDir: "{commonappdata}\ChainRemote"; Flags: ignoreversion

; 서비스 watchdog (PS2-safe — Win7/Win10 공용). 공백 없는 ProgramData 경로 = schtasks /TR 중첩인용 회피.
Source: "watchdog.ps1"; DestDir: "{commonappdata}\ChainRemote"; Flags: ignoreversion

; 서버 주소 이관기 — 기존 설치본의 ChainRemote2.toml 에서 주소 3줄만 갈아끼운다.
;   아래 3번 배치 단계는 파일이 이미 있으면 통째로 건너뛴다(거래처 자체 설정 보존). 그런데
;   서버 주소는 거래처 설정이 아니라 우리 인프라인데도 같은 가드에 묶여 갱신될 길이 없었다.
;   (ASCII 전용 — PS 는 BOM 없는 .ps1 을 시스템 ANSI 로 읽어 한글이 들어가면 파서가 깨진다.)
Source: "migrate-server-address.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion

; 바탕화면 바로가기 정리 — 거래처가 바꾼 이름을 살리고 영어 기본 아이콘 중복을 지운다.
;   (ASCII 전용 — 위 migrate-server-address.ps1 과 같은 이유.)
Source: "keep-custom-icon.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion
; 임시 원격(626.kr 초록 버튼)으로 받은 파일 정리 — 우리가 발급한 이름만 지운다(ASCII 전용, PS2).
Source: "cleanup-quick-support.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion

; 제거 로직 — Inno 가 모르는 것들(코어가 XCOPY 한 설치폴더·서비스·바로가기·watchdog)을 지운다.
;   ★{tmp} 가 아니라 ProgramData — 제거 시점엔 {tmp} 가 이미 사라지고 없다.
;   (ASCII 전용 — 위와 같은 이유.)
Source: "uninstall-core.ps1"; DestDir: "{commonappdata}\ChainRemote"; Flags: ignoreversion

; 원격 지원 중 업데이트를 깔면 바로 아래 0.5 가 그 세션을 끊는다. 끊기기 전에 재접속 grace 를
;   깔아 거래처가 수락을 다시 누르지 않아도 본사가 돌아올 수 있게 한다.
;   (ASCII 전용 — 위와 같은 이유.)
Source: "set-update-grace.ps1"; DestDir: "{tmp}"; Flags: deleteafterinstall ignoreversion

[Run]
; 0. Windows ephemeral port range 확장 (사업화 안전망 — 다른 원격 SW 의 socket 누수에 휘말리지 않게)
Filename: "netsh.exe"; Parameters: "int ipv4 set dynamicport tcp start=10000 num=55000"; StatusMsg: "Windows ephemeral port 확장 적용..."; Flags: runhidden waituntilterminated
Filename: "netsh.exe"; Parameters: "int ipv6 set dynamicport tcp start=10000 num=55000"; Flags: runhidden waituntilterminated

; 0.4. 원격 세션이 붙어 있으면 재접속 grace 를 깐다 — 반드시 0.5(프로세스 종료) '前'.
;   세션이 없으면 스크립트가 알아서 건너뛴다(무인 롤아웃에 무수락 창을 남기지 않기 위해).
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\set-update-grace.ps1"" -GraceFile ""{commonappdata}\ChainRemote\restart-grace"" -OperatorFile ""{commonappdata}\ChainRemote\session-operator"" -Log ""{commonappdata}\ChainRemote\updater.log"""; StatusMsg: "ChainRemote 재접속 준비 중..."; Flags: runhidden waituntilterminated

; 0.5. silent-install 직전 옛 ChainRemote 강제 종료 (파일 잠금 해제 + 옛/새 프로세스 공존 방지)
; ★taskkill 에 /T 를 쓰지 말 것 (2026-08-20 실사고). 푸시 업데이트는 에이전트
;   (ChainRemote.exe)가 인스톨러를 **자식 프로세스로** 띄운다. /T 는 트리째 죽이므로
;   인스톨러가 파일을 갈아 끼우기도 전에 자기 자신을 끌어내린다 — '인스톨러는 돌았는데
;   버전이 그대로'가 이것이다(17대 실패). 수동 더블클릭은 부모가 탐색기라 멀쩡해서
;   손으로 하는 검증으로는 절대 안 잡힌다.
;   /T 는 애초에 불필요하다 — RustDesk 의 자식들(--cm/--server/--connect)도 전부 이미지
;   이름이 ChainRemote.exe 라 /IM 하나로 다 걸린다. /T 가 더 잡는 건 인스톨러뿐이었다.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""try {{ Stop-Service ChainRemote -Force -ErrorAction SilentlyContinue } catch {{}; taskkill /F /IM ChainRemote.exe >$null 2>&1; Start-Sleep -Seconds 2"""; StatusMsg: "옛 ChainRemote 프로세스 정리 중..."; Flags: runhidden waituntilterminated

; 0.7. per-tenant overlay 를 silent-install '前'에 적용 (2026-07-01 fix — Win7 실측으로 확정).
;    install_me() 가 페이로드의 custom.txt 를 설치폴더로 그대로 복사하고 서비스를 즉시 시작하므로,
;    여기서 키를 심어야 서비스가 "키를 든 채" 시작해 첫 실행에 바로 enroll 된다 (재부팅 불필요).
;    (예전엔 1.4/1.5 에서 서비스 시작 '後' 적용 → 첫 실행은 키 없이 떠서 재부팅 전까진 자동등록이 안 됐다.
;     GN50840785 Win7 실설치에서 재부팅 후에야 등록된 게 이 순서 버그였다.)
;    overlay 없으면(베이스/자동업뎃) -Existing 의 기존 설치본 custom.txt 를 이어받는다.
;    ★이 단계가 silent-install '前'이라는 점이 -Existing 이 성립하는 근거다 — 코어가 {app} 을
;      rd /s /q 로 밀기 전이라 옛 custom.txt 가 아직 살아 있다. (1.4 단계는 그 뒤라 못 읽는다.)
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\extract-enroll-overlay.ps1"" -Setup ""{srcexe}"" -Stage ""{tmp}\chainremote_payload\custom.txt"" -Existing ""{code:CRAgentDir}\custom.txt"""; StatusMsg: "ChainRemote 거래처 식별 설정 적용 중..."; Flags: runhidden waituntilterminated

; 1. ChainRemote 코어 사일런트 설치 — install_me() 가 페이로드 폴더 전체를 Program Files 로 복사
;    + ChainRemote Service 등록 + 서비스 시작 + ChainRemote.lnk 단축아이콘 자동 생성.
;    (x64 = Flutter 빌드 / x86 = Sciter 빌드 — 같은 코어라 동작 동일)
Filename: "{tmp}\chainremote_payload\ChainRemote.exe"; Parameters: "--silent-install"; StatusMsg: "ChainRemote 코어 설치 중..."; Flags: runhidden waituntilterminated

; 1.4. per-tenant overlay 적용 — setup .exe 끝의 대리점 설정 blob 을 읽어 스테이징 custom.txt 를 덮어쓴다.
;    (인터랙티브/사일런트 무관하게 동작 — 패널이 만든 per-tenant .exe 면 어느 경로든 그 대리점으로 enroll.)
;    ★-Existing 이 설치폴더가 아니라 0.7 이 이미 손본 페이로드를 가리키는 게 핵심이다: 이 시점엔
;      코어가 {app} 을 밀어버려 옛 파일이 없다. 0.7 이 보존해 둔 결과를 그대로 이어받아야 1.5 가
;      대리점 설정을 도로 덮어쓰지 않는다.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\extract-enroll-overlay.ps1"" -Setup ""{srcexe}"" -Stage ""{tmp}\custom_payload\custom.txt"" -Existing ""{tmp}\chainremote_payload\custom.txt"""; StatusMsg: "ChainRemote 거래처 식별 설정 확인 중..."; Flags: runhidden waituntilterminated

; 1.5. custom.txt 절대 경로 박기 (silent-install 후) — load_custom_client() 는 설치된 exe 옆만 읽는다.
;    옛 Inno AppId 잔재로 {app} 이 다른 폴더를 가리켜도 안전하도록 절대 경로로 강제 (2026-05-26 fix).
;    경로는 CRAgentDir — 64비트 Win7 은 install_me 가 (x86) 에 설치하므로 {commonpf} 하드코딩이면 어긋난다.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$dst='{code:CRAgentDir}'; New-Item -Path $dst -ItemType Directory -Force | Out-Null; Copy-Item '{tmp}\custom_payload\custom.txt' (Join-Path $dst 'custom.txt') -Force"""; StatusMsg: "ChainRemote 분기 설정 적용 중..."; Flags: runhidden waituntilterminated

; 2. 서비스 + 잔여 프로세스 강제 정지 — toml 박기 전 필수 (file lock 해제).
;    상태는 .NET Status enum 으로 비교 — 한국어 Windows "중지됨" 문자열 미스매치 회피.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""try {{ Stop-Service ChainRemote -Force -ErrorAction SilentlyContinue } catch {{}; for ($i=0; $i -lt 30; $i++) {{ $svc = Get-Service ChainRemote -ErrorAction SilentlyContinue; if ($null -eq $svc -or $svc.Status -eq 'Stopped') {{ break }; Start-Sleep -Seconds 1 }; taskkill /F /IM ChainRemote.exe >$null 2>&1; Start-Sleep -Seconds 1"""; StatusMsg: "ChainRemote 서비스 정지 중..."; Flags: runhidden waituntilterminated

; 3. toml 을 두 경로에 동시 배치 (LICENSE_MISMATCH 근본 해결) + 자동업데이트 보존 가드
;    (dst 에 ChainRemote2.toml 이 이미 있으면 안 박는다 — 거래처 자체 설정 보존. 신규 설치만 박힘.)
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$src='{tmp}\chainremote_config'; $dst='{userappdata}\ChainRemote\config'; New-Item -Path $dst -ItemType Directory -Force | Out-Null; if (Test-Path ""$dst\ChainRemote2.toml"") {{ Write-Host 'preserved' } else {{ for ($i=0; $i -lt 5; $i++) {{ try {{ Copy-Item ""$src\*.toml"" $dst -Force -ErrorAction Stop; if ([System.IO.File]::ReadAllText(""$dst\ChainRemote2.toml"") -match 'custom-rendezvous-server') {{ break } } catch {{ Start-Sleep -Seconds 2 } } }"""; StatusMsg: "ChainRemote 설정 적용 중 (사용자)..."; Flags: runhidden waituntilterminated
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$src='{tmp}\chainremote_config'; $dst='{win}\ServiceProfiles\LocalService\AppData\Roaming\ChainRemote\config'; New-Item -Path $dst -ItemType Directory -Force | Out-Null; if (Test-Path ""$dst\ChainRemote2.toml"") {{ Write-Host 'preserved' } else {{ for ($i=0; $i -lt 5; $i++) {{ try {{ Copy-Item ""$src\*.toml"" $dst -Force -ErrorAction Stop; if ([System.IO.File]::ReadAllText(""$dst\ChainRemote2.toml"") -match 'custom-rendezvous-server') {{ break } } catch {{ Start-Sleep -Seconds 2 } } }"""; StatusMsg: "ChainRemote 설정 적용 중 (서비스)..."; Flags: runhidden waituntilterminated

; 3.5 기존 설치본의 서버 주소 이관 — 신규 설치는 위에서 이미 새 주소가 박혀 nochange 로 끝난다.
;     실패해도 원본을 그대로 두고 넘어간다. 결과는 updater.log 에 남는다.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\migrate-server-address.ps1"" -Path ""{userappdata}\ChainRemote\config\ChainRemote2.toml"" -Rs rs.626.kr -Relay relay.626.kr -Log ""{commonappdata}\ChainRemote\updater.log"""; StatusMsg: "ChainRemote 서버 주소 확인 중 (사용자)..."; Flags: runhidden waituntilterminated
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\migrate-server-address.ps1"" -Path ""{win}\ServiceProfiles\LocalService\AppData\Roaming\ChainRemote\config\ChainRemote2.toml"" -Rs rs.626.kr -Relay relay.626.kr -Log ""{commonappdata}\ChainRemote\updater.log"""; StatusMsg: "ChainRemote 서버 주소 확인 중 (서비스)..."; Flags: runhidden waituntilterminated

; 4. 서비스 재시작 — Running 도달 폴링 + 3회 재시도 + updater.log 기록 (죽으면 진단 단서 남김)
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$log='C:\ProgramData\ChainRemote\updater.log'; New-Item -Path (Split-Path $log) -ItemType Directory -Force | Out-Null; $ok=$false; for ($a=0; $a -lt 3; $a++) {{ try {{ Start-Service ChainRemote -ErrorAction Stop } catch {{ sc.exe start ChainRemote >$null 2>&1 }; for ($i=0; $i -lt 30; $i++) {{ $svc=Get-Service ChainRemote -ErrorAction SilentlyContinue; if ($svc -ne $null -and $svc.Status -eq 'Running') {{ $ok=$true; break }; Start-Sleep -Seconds 1 }; if ($ok) {{ break } }; $st=Get-Date -Format 'yyyy-MM-dd HH:mm:ss'; $res= if ($ok) {{ 'Running OK' } else {{ 'FAILED to reach Running after 3x30s' }; Add-Content -Path $log -Value ($st + ' installer: sc start ChainRemote -> ' + $res)"""; StatusMsg: "ChainRemote 서비스 시작 중..."; Flags: runhidden waituntilterminated

; 4b. 서비스 watchdog 예약작업 — 죽은 서비스를 재부팅 없이 복구 (10분 주기 SYSTEM)
Filename: "schtasks.exe"; Parameters: "/Create /TN ChainRemoteServiceWatchdog /TR ""powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\ChainRemote\watchdog.ps1"" /SC MINUTE /MO 10 /RU SYSTEM /RL HIGHEST /F"; StatusMsg: "ChainRemote 자동복구 등록 중..."; Flags: runhidden waituntilterminated
Filename: "schtasks.exe"; Parameters: "/Run /TN ChainRemoteServiceWatchdog"; Flags: runhidden waituntilterminated

; 5~7. (2026-10-01 삭제) "옛 RustDesk 잔재 정리" 네 줄이 여기 있었다 — 바탕화면 RustDesk.lnk,
;    시작 메뉴 RustDesk 폴더, HKLM Run 의 RustDesk 값을 **조건 없이** 지웠다.
;    2026-05 에 이름이 RustDesk 였던 우리 포크를 옮기던 보조였는데, 그 플릿은 다 넘어왔고
;    이제 이 이름을 가진 건 거래처가 따로 쓰는 진짜 RustDesk 뿐이다. 설치·푸시 업데이트마다
;    남의 프로그램 바로가기와 자동시작을 지우고 있었다. 우리 옛 설치의 정리는
;    chainremote_migrate.rs 가 "우리 것일 때만" 한다. 이름만 보고 지우는 줄을 되살리지 말 것.

; 8. 바탕화면 바로가기 정리 — 거래처가 바꾼 아이콘 이름 존중 + 기본 아이콘 IconLocation 갱신.
;    현장은 영어를 못 읽는 사장님을 위해 아이콘 이름을 한글("포스원격" 등)로 바꿔 쓴다(코이노
;    시절부터의 관례). 코어 설치는 바로가기를 파일 이름으로만 알아봐 업데이트마다 영어 기본
;    아이콘을 새로 만들었고, 중복이 쌓였다. 여기서는 이름이 아니라 "어느 exe 를 가리키는가"로
;    판별해, 바뀐 이름이 이미 있으면 방금 만들어진 기본 이름 쪽을 지운다.
;
;    ★2026-08-06 재작성. 종전엔 [Run] 안에 PowerShell 한 줄로 박혀 있었는데 테스트1 실기기에서
;    아무 일도 안 하고 조용히 지나갔다(짝이 같은 폴더에 같은 대상으로 멀쩡히 있었는데도).
;    한 줄짜리는 실패해도 흔적이 안 남아 원인을 좁힐 수가 없다. 스크립트 파일로 빼고 —
;      · 경로를 Inno 가 직접 박는다. 종전엔 PowerShell 안에서 %PUBLIC% 를 폈는데,
;        ExpandEnvironmentVariables 는 변수가 없으면 입력을 그대로 돌려줘 게이트가 조용히
;        열린 채 통과한다(= 무동작·무로그, 관찰된 증상과 일치).
;      · 어느 갈래로 갔든 updater.log 에 한 줄 남긴다.
;    옛 8.3 의 별도 IconLocation 단계도 여기 흡수했다 — 그 단계는 작은따옴표 안의 $env:PUBLIC 을
;    ExpandEnvironmentVariables(=%VAR% 만 해석)에 넘기고 있어 처음부터 한 번도 안 걸렸다.
;    실패해도 install 을 깨지 않는다(최악이 기본 아이콘이 남는 것 = 이 기능 생기기 전 동작).
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\keep-custom-icon.ps1"" -CommonDesktop ""{commondesktop}"" -UserDesktop ""{userdesktop}"" -StartMenuLnk ""{commonprograms}\ChainRemote\ChainRemote.lnk"" -AppExe ""{code:CRAgentDir}\ChainRemote.exe"" -IconFile ""{commonappdata}\ChainRemote\chainremote.ico"" -Log ""{commonappdata}\ChainRemote\updater.log"""; StatusMsg: "ChainRemote 바로가기 확인 중..."; Flags: runhidden waituntilterminated

; 8.4. 임시 원격 파일 정리 (2026-10-02) — 626.kr [원격지원 받기] 를 누를 때마다 다운로드 폴더에
;    RustDesk 사본(11~24MB)이 하나씩 쌓인다. 에이전트가 깔리면 쓸 일이 없다. 파일 이름이 우리가
;    발급한 것임을 증명할 때만 지우고, 지금 원격에 쓰이는 사본은 죽이지 않고 재부팅 때 지운다.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{tmp}\cleanup-quick-support.ps1"" -Log ""{commonappdata}\ChainRemote\updater.log"""; Flags: runhidden waituntilterminated

; 8.5. 인스톨 후 self-test 스모크 — Service/Process/Exe 3종 체크를 updater.log 에 PASS/FAIL 기록.
;     (경로는 CRAgentDir — 64비트 Win7 (x86) 설치까지 3개 조합 모두 정확. 종전 {commonpf} 는
;      64비트 Win7 에서 exe=False 오탐으로 SELFTEST FAIL 을 찍었다.)
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""Start-Sleep -Seconds 8; $log='C:\ProgramData\ChainRemote\updater.log'; $st=Get-Date -Format 'yyyy-MM-dd HH:mm:ss'; $svcobj=Get-Service ChainRemote -ErrorAction SilentlyContinue; $svc='None'; if ($svcobj) {{ $svc=[string]$svcobj.Status }; $procs=@(Get-Process ChainRemote -ErrorAction SilentlyContinue).Count; $exe='{code:CRAgentDir}\ChainRemote.exe'; $exists=Test-Path $exe; $verdict='FAIL'; if (($svc -eq 'Running') -and ($procs -ge 1) -and $exists) {{ $verdict='PASS' }; Add-Content -Path $log -Value ($st + ' installer: SELFTEST v{#APP_VERSION} svc=' + $svc + ' procs=' + $procs + ' exe=' + $exists + ' -> ' + $verdict)"""; StatusMsg: "ChainRemote 설치 self-test 중..."; Flags: runhidden waituntilterminated

; 8.6. 설치 환경(Win7 변종) 기록 — 거래처 환경을 파악하는 눈. Win7 은 RTM/SP1/POSReady/
;     Embedded + 에디션 + x86/x64 로 제각각이라 거래처별 실제 변종을 모르면 대응이 안 된다.
;     OS Caption/버전/SP/아키텍처 + PowerShell 버전 + UCRT(시스템/exe옆) + VC++(exe옆) 유무를
;     updater.log 에 한 줄로 남긴다. PS 2.0 안전: Get-WmiObject(CIM 아님) + '*>' 없음 + 스칼라 .Count 미사용.
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$log='C:\ProgramData\ChainRemote\updater.log'; $st=Get-Date -Format 'yyyy-MM-dd HH:mm:ss'; $os=Get-WmiObject -Class Win32_OperatingSystem -EA SilentlyContinue; $psv=$PSVersionTable.PSVersion.ToString(); $exe='{code:CRAgentDir}\ChainRemote.exe'; $ucrtSys=Test-Path ($env:windir + '\System32\ucrtbase.dll'); $ucrtLocal=Test-Path (Join-Path (Split-Path $exe) 'api-ms-win-crt-runtime-l1-1-0.dll'); $vcrLocal=Test-Path (Join-Path (Split-Path $exe) 'vcruntime140.dll'); Add-Content -Path $log -Value ($st + ' installer: ENV os=[' + $os.Caption + '] ver=' + $os.Version + ' sp=' + $os.ServicePackMajorVersion + ' arch=' + $os.OSArchitecture + ' ps=' + $psv + ' ucrt_sys=' + $ucrtSys + ' ucrt_local=' + $ucrtLocal + ' vcr_local=' + $vcrLocal)"""; StatusMsg: "ChainRemote 설치 환경 기록 중..."; Flags: runhidden waituntilterminated

; 8.7. 제어판 중복 항목 정리 — 코어(--silent-install)가 자기 이름으로 만드는 제거 항목을 숨긴다.
;    우리 설치는 2층(Inno 포장지 + 코어 자체설치)이라 [프로그램 및 기능]에 ChainRemote 가 두 줄
;    보였다(게시자 BetaposLab = Inno, ChainRemote = 코어). 거래처가 보기에 혼란스럽고 어느 쪽으로
;    지워야 하는지도 알 수 없다.
;    ★키를 지우지 않고 SystemComponent 로 '표시만' 숨긴다 — get_valid_subkey/is_installed 가
;    이 키의 InstallLocation 을 타고 설치 여부·경로를 판정하므로(windows.rs), 키를 삭제하면
;    설치본을 미설치로 오판할 위험이 있다. SystemComponent 는 화면에서만 빼는 표준 방법이라
;    그 판정 경로에 아무 영향이 없다. 32/64 view 둘 다 — 코어는 비트수에 따라 다른 view 에 쓴다.
Filename: "reg.exe"; Parameters: "add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ChainRemote /v SystemComponent /t REG_DWORD /d 1 /f /reg:64"; Flags: runhidden
Filename: "reg.exe"; Parameters: "add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ChainRemote /v SystemComponent /t REG_DWORD /d 1 /f /reg:32"; Flags: runhidden

; 9. 설치 직후 ChainRemote 실행 — 절대 경로 강제 (옛 AppId {app} mismatch 회피).
;    ★64비트 Win7 "CreateProcess 실패 코드2"의 진원지였다 — {commonpf} 는 Program Files 인데
;    실제 exe 는 (x86) 에 있어 파일을 못 찾았다(코드2 = ERROR_FILE_NOT_FOUND). CRAgentDir 로 해소.
Filename: "{code:CRAgentDir}\ChainRemote.exe"; Description: "지금 ChainRemote 실행"; Flags: nowait postinstall skipifsilent

[Registry]
; 부팅 시 자동 시작 (실행파일 = ChainRemote.exe, x64/x86 동일).
;   경로는 CRAgentDir — 종전 {app} 은 64비트 Win7 에서 exe 없는 폴더를 가리켜
;   재부팅 후 트레이가 조용히 안 떴다 (CreateProcess 코드2 의 자매 증상).
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; \
  ValueType: string; ValueName: "{#APP_NAME}"; \
  ValueData: """{code:CRAgentDir}\ChainRemote.exe"" --tray"; \
  Flags: uninsdeletevalue

; 방화벽 꺼짐 보안센터 알림 억제 (방화벽 자동 해제 관제, 마이그028). POS 는 방화벽을 끄는 게
;   관례라 "방화벽이 꺼져 있습니다" 나그가 상시 뜨고, 사장님이 무심코 누르면 방화벽이 되살아난다.
;   gpedit "보안센터 알림 끄기"와 동일한 정책 키 — SecurityHealthService 가 부팅 때 읽으므로
;   다음 재부팅부터 유효하다(런타임 코드도 관제 켤 때 같은 값을 심지만, 이미-실행 중인 서비스는
;   캐시 때문에 재부팅 전까진 미적용이라 여기서 선제적으로 박아 확실히 한다). 제거 시 원복.
Root: HKLM; Subkey: "SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications"; \
  ValueType: dword; ValueName: "DisableNotifications"; ValueData: "1"; \
  Flags: uninsdeletevalue

[UninstallRun]
; ★Inno 가 모르는 것 전부 제거 — 설치폴더는 코어가 XCOPY 로 깔아서 Inno 의 파일 목록에
;   없고, 서비스·바로가기·watchdog 예약작업도 마찬가지다. 그냥 두면 "제어판에서 지웠는데
;   서비스가 계속 도는" 상태가 된다.
;
;   ★2026-08-06 스크립트로 분리. 종전엔 [Run] 처럼 한 줄짜리 PowerShell 두 개였는데,
;   테스트1 실기기에서 제거가 목록의 항목만 없애고 실체는 하나도 안 지웠다(서비스·프로세스·
;   53개 파일·바로가기 2개 전부 생존). 전부 runhidden 이라 왜 그랬는지 흔적이 없어 원인을
;   좁힐 수가 없었다 — 같은 날 아이콘 건과 똑같은 실패다. 그래서 매 단계를 기록한다.
;
;   순서와 대기가 중요하다:
;     · watchdog 예약작업을 맨 먼저 지운다. 그건 "누가 sc delete 한 서비스를 되살리는"
;       장치라(watchdog.ps1), 제거 도중 살아 있으면 방금 지운 걸 되돌린다.
;     · 서비스 정지는 Stop-Service(무제한 대기) 대신 폴링 + 30초 데드라인. 원격 세션을
;       물고 있는 서비스는 STOP_PENDING 에 머물 수 있는데, 이 항목은 waituntilterminated
;       라 여기서 멈추면 뒤 단계가 통째로 실행되지 않는다.
;   실패해도 제거를 막지 않는다(전부 SilentlyContinue + exit 0).
;
;   ★단계 기록은 C:\Windows\Temp\ChainRemote_uninstall.log 에 남는다(2026-11-27~). 아래
;   [UninstallDelete] 가 ProgramData\ChainRemote\*.log 를 지우므로 updater.log 에 쓴 줄은
;   제거가 끝나면 사라졌다 — 테스트2 푸시 지우기(11-26)에서 Inno /LOG 만 남고 단계 기록은 없었다.
;   스크립트는 -Log 와 상관없이 늘 Temp 에 쓴다 — 옛 설치본의 항목이 -Log updater.log 를 넘겨도
;   마찬가지다(스크립트 파일은 업데이트마다 새로 깔리므로 어느 항목이 돌든 새 판이 돈다).
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{commonappdata}\ChainRemote\uninstall-core.ps1"" -AppDir ""{code:CRAgentDir}"" -Log ""{win}\Temp\ChainRemote_uninstall.log"""; Flags: runhidden waituntilterminated; RunOnceId: "CoreUninstall2"
; 숨겨둔 코어 제거 항목도 정리 (고아 레지스트리 방지). 32/64 view 둘 다.
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ChainRemote /f /reg:64"; Flags: runhidden; RunOnceId: "DelCoreArp64"
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ChainRemote /f /reg:32"; Flags: runhidden; RunOnceId: "DelCoreArp32"
; 제거 시 watchdog SYSTEM 예약작업도 정리 (고아 작업 방지)
Filename: "schtasks.exe"; Parameters: "/Delete /TN ChainRemoteServiceWatchdog /F"; Flags: runhidden; RunOnceId: "DelWatchdogTask"
; 상호 레지스트리 청소 (2026-07-14) — 기기를 다른 거래처로 재사용할 때 옛 상호("태조산 메인")가
;   남아 재enroll 시 옛 이름으로 부활하는 오염원 제거. 32/64비트 view 둘 다(설치모드 불일치 대비).
;   /reg: 스위치는 Win7+ reg.exe 지원. 값이 없어도 조용히 실패(runhidden)라 무해.
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\ChainRemote /v CustomerName /f /reg:64"; Flags: runhidden; RunOnceId: "DelCustomerName64"
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\ChainRemote /v CustomerName /f /reg:32"; Flags: runhidden; RunOnceId: "DelCustomerName32"
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\ChainRemote /v EnrollAnswer /f /reg:64"; Flags: runhidden; RunOnceId: "DelEnrollAnswer64"
Filename: "reg.exe"; Parameters: "delete HKLM\SOFTWARE\ChainRemote /v EnrollAnswer /f /reg:32"; Flags: runhidden; RunOnceId: "DelEnrollAnswer32"

[UninstallDelete]
; ProgramData 잔재 정리. 위 [UninstallRun] 이 다 끝난 뒤에 Inno 가 처리하므로, 거기서
;   실행 중이던 uninstall-core.ps1 자신도 여기서는 지울 수 있다 — 스크립트가 자기 폴더를
;   지우려 하면 실행 중 파일이라 실패한다. 그래서 여태 폴더째 남아 있었다.
;
; 제거는 사용자가 명시적으로 원한 행위라 로그까지 같이 지운다. "제어판에서 지웠는데 폴더가
;   남아 있다"는 완전 제거 기대를 배신한다. 제거 자체의 기록만은 Windows\Temp 에 남긴다
;   (위 [UninstallRun] — 지운 뒤에 무슨 일이 있었는지 볼 자리가 없으면 안 되므로).
;   ★자동 업데이트는 여기 안 걸린다. Inno 는 같은 AppId 위에 설치하면 업그레이드로 처리하고,
;   업그레이드는 [UninstallRun]/[UninstallDelete] 를 실행하지 않는다. 업데이트마다 로그가
;   날아갈 걱정은 없다는 뜻이다.
Type: files; Name: "{commonappdata}\ChainRemote\*.log"
Type: files; Name: "{commonappdata}\ChainRemote\*.ps1"
Type: files; Name: "{commonappdata}\ChainRemote\*.ico"
; 자동 업데이트가 받아 둔 설치파일 — 수십 MB 라 남으면 제일 눈에 띈다.
Type: filesandordirs; Name: "{commonappdata}\ChainRemote\pending"
; 재접속 grace(원격 중 업데이트용)와 수락카드에 띄우는 상호.
Type: files; Name: "{commonappdata}\ChainRemote\restart-grace"
Type: files; Name: "{commonappdata}\ChainRemote\session-operator"
; 접속 서버 답장 수신 상태(chainremote_rz_status) — 지운 뒤 다시 깔았을 때 옛 "수신 불가"가 남지 않게.
Type: files; Name: "{commonappdata}\ChainRemote\rz-status"
Type: files; Name: "{commonappdata}\ChainRemote\support-name.txt"
; 마지막에 빈 폴더만 정리. 언인스톨러가 든 installer 하위는 Inno 가 자기 순서에 지우므로
;   이 시점엔 아직 남아 있을 수 있고, 그러면 이 줄은 조용히 넘어간다(무해).
Type: dirifempty; Name: "{commonappdata}\ChainRemote\installer"
Type: dirifempty; Name: "{commonappdata}\ChainRemote"

[Code]
var
  EnrollPage: TInputQueryWizardPage;  // auto-enroll 거래처 상호 입력 페이지

// ── 페이로드 선택: 비트수 아니라 "윈도우 버전" 기준 (2026-07-11 월광식자재 사고) ──────────
// x64 페이로드는 Rust 1.81 빌드라 Win10+ API(GetHostNameW 등)를 써서 Win7 에선 실행 불가
//   ("GetHostNameW 를 WS2_32.dll 에서 찾을 수 없음"). 32비트 페이로드만 Rust 1.75 = Win7 호환.
//   그래서 x64 페이로드는 "64비트 AND Win8(6.2)+" 에서만 쓰고, Win7(6.1 이하)은 64비트여도
//   32비트(Win7 호환) 페이로드를 쓴다 — 32비트 exe 는 64비트 Win7 에서 WOW64 로 정상 실행.
function IsWin8OrLater(): Boolean;
var
  V: TWindowsVersion;
begin
  GetWindowsVersionEx(V);
  Result := (V.Major > 6) or ((V.Major = 6) and (V.Minor >= 2));
end;

function UseX64Payload(): Boolean;
begin
  Result := Is64BitInstallMode() and IsWin8OrLater();
end;

function UseX86Payload(): Boolean;
begin
  Result := not UseX64Payload();
end;

// ── 실제 설치 폴더 (2026-07-30 fix — 64비트 Win7 "CreateProcess 코드2" 근본 원인) ──────
// install_me() 는 %ProgramFiles% 환경변수로 설치 경로를 계산한다(windows.rs get_default_install_path).
//   i686 exe 는 64비트 Windows 에서 WOW64 로 돌아 %ProgramFiles% = "Program Files (x86)" 를 받는다.
//   반면 이 인스톨러는 ArchitecturesInstallIn64BitMode=x64compatible 라 64비트 Win7 에서도
//   {commonpf} = "Program Files" — 두 경로가 갈라진다. 그래서 64비트 Win7(= x86 페이로드 + 64비트
//   설치 모드 유일 조합)에서만 마지막 "지금 실행"이 없는 exe 를 가리켜 CreateProcess 코드2 가 떴고,
//   트레이 자동시작 Run 키·self-test 도 같은 잘못된 경로를 보고 있었다 (월광 판매포스 2026-07-29).
//   32비트 OS 는 32비트 설치 모드({commonpf}=Program Files)라, Win8+ x64 는 x64 페이로드라 안 갈라진다.
// exe 를 참조하는 모든 곳은 {commonpf} 하드코딩 대신 이 함수를 쓴다. ({commonpf32} = 64비트 OS 에선
//   "Program Files (x86)", 32비트 OS 에선 "Program Files" — 32비트 exe 의 %ProgramFiles% 와 항상 일치.)
function CRAgentDir(Param: String): String;
begin
  if UseX64Payload() then
    Result := ExpandConstant('{commonpf}\ChainRemote')
  else
    Result := ExpandConstant('{commonpf32}\ChainRemote');
end;

// ── 다운그레이드 가드 (2026-06-06) ────────────────────────────────
// 설치된 버전이 이 인스톨러보다 높으면 설치 거부. 의도적 롤백은 /FORCE=1 로만.
procedure CRLog(Msg: String);
begin
  try
    if not DirExists(ExpandConstant('{commonappdata}\ChainRemote')) then
      CreateDir(ExpandConstant('{commonappdata}\ChainRemote'));
    SaveStringToFile(ExpandConstant('{commonappdata}\ChainRemote\updater.log'),
      GetDateTimeString('yyyy-mm-dd hh:nn:ss', '-', ':') + ' ' + Msg + #13#10, True);
  except
  end;
end;

// ── auto-enroll: 거래처 상호 수집 + 레지스트리 기록 ─────────────────────────
// 한국어 상호를 파일(CP949)/custom.txt 로 보내면 인코딩이 깨진다 → 레지스트리 REG_SZ(유니코드 네이티브)에 기록.
// 에이전트(Rust)가 HKLM\SOFTWARE\ChainRemote\CustomerName 을 읽어 enroll 시 거래처명으로 쓴다.
// 설치자의 답 — 같은 상호가 이미 있을 때 "같은 매장 교체(replace) / 다른 매장(new)".
//   에이전트가 enroll 에 실어 보내고 한 번 쓰고 지운다(chainremote_heartbeat.rs read_enroll_answer).
//   빈 문자열이면 값을 지운다 — 이전 설치의 답이 남아 이번 상황에 붙으면 안 된다.
procedure CRWriteEnrollAnswer(Answer: String);
begin
  if Answer = '' then begin
    RegDeleteValue(HKLM, 'SOFTWARE\ChainRemote', 'EnrollAnswer');
    Exit;
  end;
  if RegWriteStringValue(HKLM, 'SOFTWARE\ChainRemote', 'EnrollAnswer', Answer) then
    CRLog('installer: EnrollAnswer=' + Answer)
  else
    CRLog('installer: EnrollAnswer write FAILED');
end;

// 상호 페이지에서 [다음]을 누르는 순간 패널에 같은 상호가 있는지 묻는다(2026-09-30).
//   서버는 이제 상호만 보고 합치지 않는다. 그 매장 포스를 바꾼 것인지, 이름만 같은 다른 매장인지는
//   설치하는 사람이 제일 잘 알고, 화면이 알려 주면 기억하지 않아도 된다. 조회가 안 되면(오프라인·
//   overlay 없음) 묻지 않고 넘어간다 — 서버가 공인 IP 로 판단하고, 그래도 애매하면 패널에 묻는다.
function NextButtonClick(CurPageID: Integer): Boolean;
var
  Name, OutFile, Params, Seen: String;
  Code: Integer;
  Lines: TArrayOfString;
  Answer: Integer;
begin
  Result := True;
  if not Assigned(EnrollPage) then Exit;
  if CurPageID <> EnrollPage.ID then Exit;
  Name := Trim(EnrollPage.Values[0]);
  CRWriteEnrollAnswer('');   // 이번 설치의 답은 아래에서 새로 정한다
  if Name = '' then Exit;
  try
    ExtractTemporaryFile('enroll-check.ps1');
  except
    CRLog('installer: enroll-check.ps1 extract failed -> skip check');
    Exit;
  end;
  OutFile := ExpandConstant('{tmp}\enroll-check.txt');
  DeleteFile(OutFile);
  Params := '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\enroll-check.ps1') + '"'
    + ' -Setup "' + ExpandConstant('{srcexe}') + '"'
    + ' -Name "' + Name + '"'
    + ' -Out "' + OutFile + '"'
    + ' -Log "' + ExpandConstant('{commonappdata}\ChainRemote\updater.log') + '"';
  if not Exec('powershell.exe', Params, '', SW_HIDE, ewWaitUntilTerminated, Code) then begin
    CRLog('installer: enroll-check exec failed -> skip check');
    Exit;
  end;
  if Code <> 1 then Exit;   // 0 = 동명 없음, 2 = 조회 불가 → 둘 다 그냥 진행
  if not LoadStringsFromFile(OutFile, Lines) then Exit;
  if GetArrayLength(Lines) < 3 then Exit;
  if Lines[2] = 'true' then begin
    // 그 기기가 지금 켜져 있다 — 교체가 아니라 두 번째 포스(메인+오더)이거나 동명 매장이다.
    //   서버가 어차피 새 행으로 두고 알림을 띄우므로 여기서는 묻지 않고 알려만 준다.
    CRLog('installer: same name exists and alive (' + Lines[1] + ') -> proceed as new device');
    Exit;
  end;
  Seen := '';
  if (GetArrayLength(Lines) >= 4) and (Lines[3] <> '') then
    Seen := #13#10 + '마지막 접속: ' + Copy(Lines[3], 1, 16) + ' (UTC)';
  Answer := MsgBox(
    '"' + Name + '" 은(는) 이미 등록된 거래처입니다.' + #13#10 +
    '원격 ID: ' + Lines[1] + Seen + #13#10 + #13#10 +
    '이 매장의 포스를 새것으로 바꾸는(교체) 설치인가요?' + #13#10 + #13#10 +
    '[예]     같은 매장 — 포스 교체 (지원 이력을 이어갑니다)' + #13#10 +
    '[아니오]  이름만 같은 다른 매장 (새 거래처로 등록합니다)' + #13#10 +
    '[취소]    상호를 다시 입력합니다',
    mbConfirmation, MB_YESNOCANCEL);
  if Answer = IDYES then begin
    CRWriteEnrollAnswer('replace');
  end else if Answer = IDNO then begin
    CRWriteEnrollAnswer('new');
  end else begin
    Result := False;   // 상호 페이지에 머문다
  end;
end;

procedure CRWriteCustomerName(Name: String);
begin
  if Name = '' then Exit;  // 빈칸이면 안 쓴다 → 서버가 hostname placeholder 로 명명.
  try
    if RegWriteStringValue(HKLM, 'SOFTWARE\ChainRemote', 'CustomerName', Name) then
      CRLog('installer: CustomerName registry write OK')
    else
      CRLog('installer: CustomerName registry write FAILED');
  except
    CRLog('installer: CustomerName registry write EXCEPTION');
  end;
end;

procedure InitializeWizard();
begin
  // 거래처 상호 입력 페이지 (라이선스 동의 다음). 자동업뎃(/VERYSILENT)은 마법사를 안 띄우므로 안 뜬다 →
  //   기존 푸시/업데이트 플로우 무영향. ssPostInstall 의 WizardSilent 가드가 silent 기록도 막는다.
  EnrollPage := CreateInputQueryPage(wpLicense,
    '거래처 상호',
    '이 PC가 설치될 매장(거래처)의 상호를 입력하세요.',
    '신규·재설치 관계없이 항상 입력하세요. 같은 매장이면 같은 상호를 그대로 넣으면 됩니다.' + #13#10 +
    '(재설치는 아무 변화 없고, 포스 교체·기기 이동은 서버가 상호로 알아서 정리합니다.)' + #13#10 +
    '비워두면 임시 이름으로 등록되고 패널에서 지정할 수 있습니다.');
  EnrollPage.Add('상호 (매장명):', False);
end;

function CRCmpVer(A, B: String): Integer;
var
  av, bv, p: Integer;
begin
  Result := 0;
  while (Result = 0) and ((Length(A) > 0) or (Length(B) > 0)) do begin
    p := Pos('.', A);
    if p > 0 then begin av := StrToIntDef(Copy(A, 1, p - 1), 0); Delete(A, 1, p); end
    else begin av := StrToIntDef(A, 0); A := ''; end;
    p := Pos('.', B);
    if p > 0 then begin bv := StrToIntDef(Copy(B, 1, p - 1), 0); Delete(B, 1, p); end
    else begin bv := StrToIntDef(B, 0); B := ''; end;
    if av > bv then Result := 1 else if av < bv then Result := -1;
  end;
end;

function CRInstalledVer(): String;
var
  v: String;
begin
  Result := '';
  if RegQueryStringValue(HKLM, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{8B6F7E2A-1D4C-4A3F-9E5B-3F2C1D7E8B4A}_is1', 'DisplayVersion', v) then Result := v
  else if RegQueryStringValue(HKLM, 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{8B6F7E2A-1D4C-4A3F-9E5B-3F2C1D7E8B4A}_is1', 'DisplayVersion', v) then Result := v;
end;

// '거래처 상호' 페이지는 항상 띄운다 (2026-07-14 "상호 = 교체 키" 재설계).
//   종전엔 재설치에서 숨겼는데(이름 오염 우려) "어느 땐 넣고 어느 땐 패스" 조건 분기가
//   현장 혼란만 낳았다. 이제 단일 룰 = 언제나 그 매장 상호 입력. 서버 enroll 매트릭스가
//   같은 상호(정규화 일치)면 무변화, 다른 매장 상호면 기기 이동/교체로 판정하고, 애매하면
//   패널 알림으로 마스터에게 넘기므로 재설치 때 상호를 넣어도 오염되지 않는다.
//   자동업뎃(/VERYSILENT)은 애초에 마법사가 안 떠서 무관.

function InitializeSetup(): Boolean;
var
  Installed: String;
begin
  Result := True;
  if ExpandConstant('{param:FORCE|0}') = '1' then Exit;
  Installed := CRInstalledVer();
  if (Installed <> '') and (CRCmpVer(Installed, '{#APP_VERSION}') > 0) then begin
    CRLog('installer: DOWNGRADE-GUARD blocked (installed=' + Installed + ' > setup={#APP_VERSION})');
    if not WizardSilent() then
      MsgBox('이미 더 높은 버전(' + Installed + ')이 설치되어 있어 설치를 중단합니다.' + #13#10 + '(강제 설치 시 /FORCE=1)', mbError, MB_OK);
    Result := False;
    Exit;
  end;
  // 임시 시작 진단 팝업(2026-06-15 향우정 설치실패 규명용)은 제거됨(2026-06-18).
  //   정상 설치 확인 완료. 자동업뎃/수동설치 모두 팝업 없이 진행한다. 설치 전 쓰기검증은
  //   아래 PrepareToInstall() 이 (팝업 없이) 계속 수행한다. 실패했을 때만 [권한 복구할까요?]
  //   를 한 번 묻고, 복구가 되면 그대로 설치를 이어간다 (2026-09-07).
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then begin
    // 옛 Agent32 단독 인스톨러(2026-06-10, 테스트 POS 1대에만 배포됨)의 제어판 중복 항목 정리.
    // 같은 경로/서비스에 덮어 설치되므로 uninstall 레지스트리 키만 지우면 된다.
    RegDeleteKeyIncludingSubkeys(HKLM, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{7C4D9A2E-5B31-4F8C-B2D6-1E9F3A6C8D52}_is1');
    RegDeleteKeyIncludingSubkeys(HKLM, 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{7C4D9A2E-5B31-4F8C-B2D6-1E9F3A6C8D52}_is1');
  end;
  if CurStep = ssPostInstall then begin
    // auto-enroll — 인터랙티브 설치면 입력한 상호를 레지스트리에 기록(에이전트 enroll 시 사용).
    //   자동업뎃(/VERYSILENT)은 WizardSilent=True 라 스킵 = 기존 CustomerName 보존(상호가 안 지워짐).
    if (not WizardSilent()) and Assigned(EnrollPage) then
      CRWriteCustomerName(Trim(EnrollPage.Values[0]));
    // ★설치는 됐지만 대리점 식별자가 없는 경우를 사람에게 알린다(2026-08-16 감사 S2).
    //   extract-enroll-overlay.ps1 이 남긴 표식이다. 이 상태의 PC 는 로컬에선 멀쩡히 돌지만
    //   관리 패널에 **영영 안 뜬다** — 자동 등록도, 자동 업데이트도 못 받는다. 여태 이 실패는
    //   아무 흔적 없이 지나갔고, 나중에 원격이 필요할 때에야 "목록에 없다"로 드러났다.
    //   원인은 대개 파일이 받아지다 끝이 잘린 것이다(오버레이는 인스톨러 본체 뒤에 붙어 있어
    //   Inno 자체 무결성 검사에 안 걸린다).
    //   ★조용한 설치(/VERYSILENT = 자동 업데이트)에서는 절대 띄우지 않는다 — 아무도 못 누르는
    //   모달이 뜨면 업데이트가 그 자리에서 멈춘다. 그 경로는 기존 설정을 물려받으므로 해당 없음.
    if (not WizardSilent()) and FileExists('C:\ProgramData\ChainRemote\no-enroll-key.flag') then
      MsgBox('설치는 끝났지만 대리점 식별 정보가 들어 있지 않습니다.' + #13#10#13#10 +
             '이 상태로 두면 이 PC 는 관리 패널에 등록되지 않아, 원격 지원도 자동 업데이트도 받을 수 없습니다.' + #13#10#13#10 +
             '설치 파일이 받아지는 도중 손상됐을 가능성이 큽니다.' + #13#10 +
             '관리 패널의 [에이전트 다운로드] 에서 파일을 다시 받아 설치해 주세요.',
             mbError, MB_OK);
  end;
end;

// ── 설치 전 쓰기 보호 자가진단 + 권한 자동 복구 (2026-06-15, 복구 2026-09-07) ────
// {app}(=Program Files\ChainRemote)에 실제 파일 쓰기를 미리 시도한다. 쓰기 보호
//   (쓰기 필터 UWF/FBWF/EWF · 폴더 Deny 권한 · 백신 실시간 차단)면 설치 도중(install_me
//   복사 단계)에 뜨던 암호 같은 'CreateFile 실패 코드5' / '디렉터리 생성 액세스 거부'
//   대신, 여기서 원인+처방을 한글로 보여주고 깔끔히 중단한다. (향우정 Win7 32bit 사고를 드러냄.)
// 자동 업데이트(/VERYSILENT, 이미 설치돼 쓰기 가능한 기기)는 중단하지 않는다 — 기존 플로우 무영향.
//
// 2026-09-07 — 안내만으로는 부족했다. 향우정 POS(Win7 SP1 32비트 Enterprise K)가
//   admin=yes 로 승격됐는데도 C:\Program Files\ChainRemote 쓰기가 거부돼(2026-09-03 실측
//   화면: os=6.1 sp=1 mode=x86 admin=yes) 안내문을 읽어도 사장님이 할 수 있는 일이 없었고,
//   결국 사람이 현장에 가서 cmd 로 takeown/icacls 를 쳐야 했다. 그 복구를 인스톨러가 직접 한다.
//   ★이 코드는 write-probe 가 실패한 기기에서만 탄다 — 정상 기기는 위에서 Exit 하므로 무영향.
function CRUacOff(): Boolean;
var
  V: Cardinal;
begin
  // EnableLUA=0 이면 UAC 꺼짐. 값이 없으면 기본(켜짐)으로 본다.
  Result := False;
  if RegQueryDWordValue(HKLM, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'EnableLUA', V) then
    Result := (V = 0);
end;

function CRDiag(): String;
var
  V: TWindowsVersion;
  S: String;
begin
  // 실패해도([Files] 전) updater.log/메시지에 남길 환경 한 줄. 향우정류 진단의 핵심 데이터.
  GetWindowsVersionEx(V);
  S := 'os=' + IntToStr(V.Major) + '.' + IntToStr(V.Minor) + ' sp=' + IntToStr(V.ServicePackMajor);
  if Is64BitInstallMode() then S := S + ' mode=x64' else S := S + ' mode=x86';
  // 핵심: 이 설치가 실제로 관리자 권한으로 승격됐는지. no 면 "권한 승격 실패"가 범인.
  if IsAdminInstallMode() then S := S + ' admin=yes' else S := S + ' admin=no';
  // ★향우정 실측(2026-09-07)의 진짜 원인: UAC 꺼짐(EnableLUA=0). 이 상태에선 관리자로 승격된
  //   인스톨러도 Program Files 에 폴더를 못 만든다(탐색기·cmd 는 됨). admin=yes 인데 쓰기 거부면
  //   먼저 볼 값이라 진단 한 줄에 같이 싣는다.
  if CRUacOff() then S := S + ' uac=off' else S := S + ' uac=on';
  Result := S;
end;

// 실제 쓰기 시험 — 폴더가 없으면 만들어 보고, 프로브 파일을 쓴 뒤 지운다.
//   복구 전/후로 여러 번 부르므로 함수로 뺐다 (판정 기준이 한 곳이라 갈라질 수 없다).
function CRWriteProbe(Dir: String): Boolean;
var
  Probe: String;
begin
  Result := True;
  if not DirExists(Dir) then
    Result := ForceDirectories(Dir);
  if Result then begin
    Probe := Dir + '\.cr_writetest.tmp';
    Result := SaveStringToFile(Probe, 'chainremote write probe', False);
    if Result then DeleteFile(Probe);
  end;
end;

// cmd /c 로 한 줄 실행. 종료 코드는 로그용 참고값일 뿐 — 성공 판정은 항상 재프로브로 한다.
//   (icacls 는 하위 항목 일부가 실패해도 0 이 아닌 코드를 내는데, 정작 우리가 필요한 폴더는
//    고쳐져 있는 경우가 흔하다. 종료 코드로 판정하면 멀쩡한 복구를 실패로 오독한다.)
function CRRun(Cmd: String): Integer;
var
  Code: Integer;
begin
  Code := -1;
  if not Exec(ExpandConstant('{cmd}'), '/c ' + Cmd, '', SW_HIDE, ewWaitUntilTerminated, Code) then
    Code := -1;
  Result := Code;
end;

// 권한 복구 3단계. 되는 즉시 멈춘다 (최소 개입 — 필요 없는 단계는 아예 실행하지 않는다).
//
// ★그룹은 이름이 아니라 well-known SID 로 지정한다:
//     *S-1-5-32-544 = Administrators, *S-1-5-18 = SYSTEM
//   한국어 Enterprise K / 복제 이미지에서는 그룹명 해석이 안 되는 기기가 있어
//   `icacls ... /grant Administrators:F` 가 조용히 실패한다. SID 는 언어·이미지와 무관하게 항상 맞는다.
// ★인자를 통째로 따옴표로 감싼다 — (OI)(CI) 의 괄호를 cmd 가 블록 문자로 삼키지 않게.
function CRFixAcl(Dir: String): Boolean;
var
  Parent: String;
  Code: Integer;
begin
  Parent := ExtractFileDir(Dir);   // C:\Program Files

  // [1] 잔재 폴더 제거. 실패한 설치가 남긴 못 쓰는 폴더가 막고 있는 경우가 가장 흔하다.
  //     코어 --silent-install 도 어차피 설치 직전 같은 폴더를 rd /s /q 로 민다
  //     (windows.rs get_uninstall) — 새로 만드는 위험이 아니라 이미 일어나는 일이다.
  //     서비스가 파일을 물고 있으면 실패하는데, 무시하고 다음 단계로 간다.
  if DirExists(Dir) then begin
    Code := CRRun('rd /s /q "' + Dir + '"');
    CRLog('installer: ACL-FIX [1] rd ' + Dir + ' -> ' + IntToStr(Code));
    if CRWriteProbe(Dir) then begin
      CRLog('installer: ACL-FIX recovered at [1] (stale folder)');
      Result := True;
      Exit;
    end;
  end;

  // [2] 우리 폴더의 소유권 회복 + 상속 기본값 복원 + Administrators/SYSTEM 명시 부여.
  //     takeown 의 `/r /d y` 는 한국어 Windows 에서 /d 인수 해석이 깨지는 사례가 있어
  //     비재귀 형태를 먼저 시도한다. 둘 다 실패해도 무해하다 — 판정은 재프로브가 한다.
  CRRun('takeown /f "' + Dir + '"');
  CRRun('takeown /f "' + Dir + '" /r /d y');
  CRRun('icacls "' + Dir + '" /reset /t /c /q');
  CRRun('icacls "' + Dir + '" /grant "*S-1-5-32-544:(OI)(CI)F" /t /c /q');
  CRRun('icacls "' + Dir + '" /grant "*S-1-5-18:(OI)(CI)F" /t /c /q');
  CRLog('installer: ACL-FIX [2] takeown+icacls on ' + Dir);
  if CRWriteProbe(Dir) then begin
    CRLog('installer: ACL-FIX recovered at [2] (own folder acl)');
    Result := True;
    Exit;
  end;

  // [3] 부모(Program Files) 자체가 막힌 경우 — 폴더를 만들지도 못한 상태다.
  //     ★비재귀(/t 없음). Program Files 전체를 훑으면 수만 개 파일에 수십 분이 걸리고
  //     다른 프로그램의 명시적 권한까지 갈아엎는다. 폴더 하나에 ACE 를 더할 뿐이고,
  //     그 내용(Administrators 에 상속 가능한 모든 권한)은 Windows 기본값 복원이지 약화가 아니다.
  CRRun('icacls "' + Parent + '" /grant "*S-1-5-32-544:(OI)(CI)F"');
  CRLog('installer: ACL-FIX [3] grant on parent ' + Parent);
  Result := CRWriteProbe(Dir);
  if Result then
    CRLog('installer: ACL-FIX recovered at [3] (parent acl)')
  else
    CRLog('installer: ACL-FIX exhausted - still not writable');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Dir, Diag, Tried, Uac: String;
begin
  Result := '';
  Dir := ExpandConstant('{app}');
  Diag := CRDiag();
  if CRWriteProbe(Dir) then begin
    CRLog('installer: write-probe OK (' + Dir + ') ' + Diag);
    Exit;
  end;
  if WizardSilent() then begin
    // 자동 업데이트 경로(이미 설치돼 쓰기 가능한 기기)는 기존대로 진행 — 무영향.
    //   ★여기서는 복구를 시도하지 않는다. 사람이 확인할 수 없는 경로에서 시스템 폴더 권한을
    //   건드리지 않는다는 뜻이다. 애초에 미설치 기기는 수동 설치가 필요하므로 손해도 없다.
    CRLog('installer: write-probe FAILED (' + Dir + ') silent -> proceed; ' + Diag);
    Exit;
  end;
  CRLog('installer: write-probe FAILED (' + Dir + ') interactive; ' + Diag);

  // 사람에게 한 번 묻고, 승낙하면 인스톨러가 직접 고친다. 현장 출동 + cmd 수동 타이핑 대체.
  Tried := '';
  if MsgBox(
       '[ChainRemote 설치 준비]' + #13#10 + #13#10 +
       Dir + ' 폴더에 파일을 쓸 수 없습니다.' + #13#10 +
       '이 폴더의 권한이 잘못되어 있습니다.' + #13#10 + #13#10 +
       '지금 권한을 복구하고 설치를 계속할까요?' + #13#10 + #13#10 +
       '[예] 를 누르면 ChainRemote 폴더의 권한만 정상으로 되돌린 뒤' + #13#10 +
       '설치를 이어서 진행합니다. 다른 프로그램에는 영향이 없습니다.',
       mbConfirmation, MB_YESNO) = IDYES then begin
    // 진행 표시는 부가 기능이다 — 여기서 예외가 나서 설치가 죽는 일이 없게 감싼다.
    try
      WizardForm.StatusLabel.Caption := 'ChainRemote 폴더 권한 복구 중...';
    except
    end;
    if CRFixAcl(Dir) then begin
      CRLog('installer: write-probe OK after ACL-FIX (' + Dir + ') ' + Diag);
      Exit;   // 복구 성공 → 그대로 설치를 이어간다.
    end;
    Tried := '권한 자동 복구를 시도했지만 실패했습니다.' + #13#10;
  end;

  CRLog('installer: write-probe FAILED after ACL-FIX -> abort; ' + Diag);
  // UAC 가 꺼진 기기는 권한 복구로 안 풀린다(향우정: EnableLUA=1 + 재부팅이 답이었다).
  //   그 처방을 목록 앞에 세운다 — 아래 1)~3) 을 다 해 봐도 소용없는 기기라서다.
  Uac := '';
  if CRUacOff() then
    // ★줄 첫머리에 #13#10 을 두면 ISPP 가 전처리 지시문으로 읽어 컴파일이 죽는다(2026-09-07 실측).
    Uac := #13#10 +
      '★ 이 PC 는 사용자 계정 컨트롤(UAC)이 꺼져 있습니다.' + #13#10 +
      '   이 상태에서는 설치 프로그램이 폴더를 만들 수 없습니다.' + #13#10 +
      '   제어판 → 사용자 계정 → [사용자 계정 컨트롤 설정 변경] →' + #13#10 +
      '   슬라이더를 "알림 안 함" 위로 올리고 재부팅한 뒤 다시 설치해 주세요.' + #13#10;
  Result :=
    '[ChainRemote 설치 불가 — 폴더에 쓸 수 없습니다]' + #13#10 + #13#10 +
    Dir + ' 에 파일을 쓸 수 없습니다 (액세스 거부).' + #13#10 +
    Tried +
    Uac +
    '아래 순서로 확인해 주세요:' + #13#10 + #13#10 +
    '1) 설치 파일 우클릭 → "관리자 권한으로 실행" 으로 다시 시도.' + #13#10 + #13#10 +
    '2) 백신/보안 SW 실시간 차단이면 일시 해제 후 재시도.' + #13#10 + #13#10 +
    '3) 그래도 안 되면 디스크 오류일 수 있습니다.' + #13#10 +
    '   [컴퓨터] → C: 드라이브 우클릭 → 속성 → [도구] 탭 →' + #13#10 +
    '   [검사] 실행, 재부팅한 뒤 다시 설치해 주세요.' + #13#10 + #13#10 +
    '진단 정보: ' + Diag + #13#10 +
    '(로그: C:\ProgramData\ChainRemote\updater.log)';
end;
