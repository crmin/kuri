# 접근 로그 파일 I/O 절감과 Logs 설정

## 목표

한도에 찬 `access.log`를 요청마다 다시 쓰는 동작을 줄입니다. macOS Settings의 General 탭에서 Kubernetes 아래에 `Logs`를 배치합니다. 로그 디렉터리, 최대 크기, 최대 보관 기간을 편집하고 저장하는 영역을 위에 두고, 간격을 둔 뒤 About의 `Show Logs`와 `Open Log Directory`를 배치합니다.

## 조사 결과

- 12월 6일 공유 기록의 30분 구간에서 요청 1,724건이 새 로그 0.72 MB를 만들었고, macOS는 논리적 쓰기 179.7 GB와 kuri CPU 에너지 307.4 J를 집계했습니다. 같은 날 비교 구간은 요청 2,324건, 쓰기 39 MB, CPU 에너지 0.59 J였습니다. 당시 설치본 1.3.1과 현재 `main`에 동일한 정리 경로가 있습니다. 이 기록에는 SSD 소비 전력 실측값이 없습니다. [공유 기록](https://chatgpt.com/s/cx_6b165f2237ac8191b6833ed71d7a0a76)
- `Writer.Write`는 만료 시점 또는 용량을 넘길 때 `compact`를 호출합니다. `compact`는 보존할 줄을 임시 파일에 복사하고 `Sync`한 뒤 원본을 교체합니다. 용량에 도달한 상태에서 한 줄을 비우고 새 한 줄을 넣으면 파일이 계속 한도 근처에 남습니다. 만료 경계를 작은 간격으로 넘는 경우에도 같은 복사 경로를 반복합니다. 평상시에는 한 줄씩 파일을 열어 추가하고 닫습니다. [writer.go](../../internal/accesslog/writer.go#L105)
- 기존 명세는 단일 JSON Lines 파일, 기본 100 MiB와 72시간, 추가 직전 보존 기준 평가, 시작과 종료 기록 및 포그라운드 출력입니다. 프록시는 프로세스 잠금 아래 같은 writer로 요청과 수명주기 이벤트를 처리합니다. [초기 요구사항](../reqs/2026-11-26-init.md#로깅) [server.go](../../internal/daemon/server.go#L29)
- `go test ./internal/accesslog ./internal/settings -count=1`과 `go test ./cmd/kuri-launcher -run '^Test(SettingsTabsAndAbout|SettingsEditPayloads)$' -count=1`이 통과했습니다.

## 파일 I/O 대안과 선택

| 대안 | Kuri에서 얻는 효과와 비용 |
| --- | --- |
| 정리하는 시점에 오래된 줄을 묶어서 제거 | 정리 후 여유가 생겨 다음 전체 복사가 늦어집니다. 기존 파일 경로, 포맷, `Show Logs`, 추가 직전 상한 평가를 유지할 수 있습니다. 정리할 때마다 남은 파일을 한 번 복사하고 보관 한도에 도달하기 전에 일부 줄을 제거합니다. |
| 크기와 시간 구간별 파일로 회전 | 기존 내용을 복사하는 일을 대부분 없앨 수 있습니다. 파일 단위 삭제의 보존 경계, 기존 파일 전환, `Show Logs`의 열람 범위를 새로 정해야 합니다. |
| 파일 디스크립터 재사용 또는 메모리에서 쓰기 묶기 | 평상시의 `open`/`close` 또는 작은 `write`를 줄일 수 있습니다. 전체 파일 정리 비용은 남습니다. 버퍼링에는 로그 표시 지연, 강제 종료 시 유실 가능성, 정상 종료 시 배출 처리가 따릅니다. |

첫 변경은 정리할 때 여유 공간과 보관 시간을 확보하는 방식으로 진행합니다. Apple은 작은 디스크 작업을 묶고 불필요한 쓰기와 저장 장치 동기화를 줄인 뒤 Instruments에서 재측정하도록 안내합니다. 이번에는 `Sync`의 호출 횟수를 정리 횟수와 함께 줄이고, 기존 파일 교체의 실패 처리를 유지합니다. 회전이나 버퍼링은 잔여 I/O가 실제 측정에서 큰 경우에 다시 평가할 후보입니다. [Apple Minimize I/O](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/MinimizingIO.html) [Apple Reducing disk writes](https://developer.apple.com/documentation/xcode/reducing-disk-writes.md) [logrotate 파일 교체 방식](https://github.com/logrotate/logrotate/blob/main/logrotate.8.in)

### 정리 동작

1. 새 줄을 추가하기 직전 기존과 같은 크기와 나이 상한을 확인합니다. 손상 복구만 필요한 경우에는 유효한 줄과 순서를 유지합니다. 새 줄 자체가 상한보다 크면 기존 오류를 반환합니다. 실제 만료 시점보다 오래된 새 이벤트의 파일 저장과 콘솔 전달도 기존 규칙을 따릅니다.
2. 이미 기록된 줄 중 실제로 만료된 줄이 있으면 `min(1시간, 최대 보관 기간 / 16)` 안에 만료될 줄까지 한 번에 제거합니다. 시간 경계는 각 줄에 들어 있는 이벤트 시각으로 비교합니다. 새 이벤트에는 기존의 실제 만료 시점을 적용합니다. 예를 들어 기본 72시간에서는 나이 기준 정리 시 약 71시간 된 줄부터 제거될 수 있습니다.
3. 나이 조건 적용 후 새 줄까지 더했을 때 용량이 상한을 넘으면, 새 줄을 포함해 설정값의 약 90%까지 떨어지도록 파일에 먼저 기록된 줄부터 제거합니다. 새 줄 하나가 90%를 초과하고 상한 이내라면 그 줄을 보존합니다. 기본 100 MiB에서는 정리 직후 약 90 MiB부터 다시 채웁니다. 개별 줄의 크기와 나이 조건에 따라 실제 남는 크기는 더 작을 수 있습니다.
4. 잠금 안에서 기존 임시 파일 교체 경로를 사용하고, 교체 성공 후에만 인덱스를 갱신합니다. 정리와 추가는 기존 수명주기와 로그 순서를 유지합니다. 유휴 상태에서는 기록과 정리를 실행할 타이머를 만들지 않습니다.

**승인할 동작 변경**은 아직 한도에 도달하지 않은 줄이 정리 시 함께 제거될 수 있다는 점입니다. 위 10%와 최대 1시간은 계획에서 제안한 값입니다. 크기만 계속 한도를 넘는 정상 입력에서 기존 방식은 약 100 MiB를 새 줄마다 다시 쓰고, 제안 방식은 대략 10 MiB의 새 로그마다 약 90 MiB를 다시 씁니다. 두 수치는 코드를 기준으로 한 예상치입니다. 만료가 임박한 요청이 늦게 끝나는 경우와 일반적인 파일 시스템 비용은 실험으로 확인합니다.

## Logs 설정 계약

| General > Logs | 초기값 | 동작 |
| --- | --- | --- |
| Log Directory | `~/.kuri` | `Choose...`에서 기존 디렉터리 하나를 선택하거나 절대 경로를 입력합니다. 그 안의 `access.log`를 사용합니다. |
| Maximum Size | `100 MiB` | 정수 `1`~`512` MiB. 메모리의 줄 인덱스와 정리 시 한 번에 복사하는 크기를 제한합니다. |
| Maximum Retention | `72 hours` | 정수 `1`~`8760`시간. 시간은 60분 단위의 경과 시간으로 계산합니다. |

- `Save Log Settings`로 세 필드를 한 번에 저장합니다. 기존 `Save All`과 닫기 시 저장, 폐기, 취소 절차에도 포함합니다. 저장 영역 아래의 두 버튼 행과는 기존 설정 그룹과 같은 18pt 간격을 둡니다. 경로 입력이 길어도 필드와 버튼을 계속 조작할 수 있도록 AppKit의 기존 스크롤과 키보드 순서를 사용합니다.
- `settings.yaml`에는 기본값과 다른 `logs.directory`, `logs.max_size_mib`, `logs.max_age_hours`만 기록하는 방안을 적용합니다. 누락 필드는 개별 기본값을 쓰고 명시한 0, 음수, 분수, 범위 초과와 잘못된 경로는 검증 오류로 처리합니다. 사용자 입력은 보존하고 저장 버튼 위에 영문 오류를 표시합니다. 같은 값의 재저장은 기존 Store의 변경 감지를 사용합니다.
- 정책은 실행 중인 프록시에 재시작 없이 적용합니다. 축소된 한도는 다음 추가 전에 적용합니다. 이전 디렉터리의 파일은 보존하며 새 위치의 용량과 보관 정책은 새 위치에서 관리하는 파일에 적용합니다. 기본값으로 재설정 시 설정만 초기화합니다. 설정 Import/Export에는 현재 선택 항목 계약을 적용합니다.
- `Show Logs`는 현재 적용 경로의 `access.log`를 기본 텍스트 편집기에서 엽니다. `Open Log Directory`는 같은 디렉터리를 Finder에서 엽니다. 프록시가 정지했을 때는 저장한 경로를 사용합니다. 미저장 입력과 적용 대기 중인 경로로 두 버튼의 대상이 바뀌지 않아야 합니다. 저장 또는 재시도 응답으로 대상을 갱신합니다. [현재 버튼 동작](../../cmd/kuri-launcher/settings_darwin.m#L986)
- 새 경로는 일반 디렉터리여야 하고 `access.log`는 사용자 소유의 일반 파일이어야 합니다. 최종 파일의 심볼릭 링크, 특수 파일 및 하드 링크를 거부하고 새 파일은 `0600`으로 생성합니다. 동일한 실제 디렉터리를 다른 표기로 저장하더라도 writer를 중복으로 열지 않도록 판별합니다. 사용자 지정 디렉터리의 기존 파일은 비어 있거나 전체가 Kuri 이벤트 형식의 완전한 JSON Lines일 때만 이어서 씁니다. 외부 프로그램의 로그나 출처를 확인할 수 없는 손상 파일이 있으면 원본을 보존하고 다른 폴더를 고르도록 안내합니다. 기본 디렉터리에 있던 로그에는 기존 손상 복구를 적용합니다.
- 앱이 저장 전에 대상 파일을 읽어 충돌과 권한을 확인합니다. 실행 중인 프록시는 자신의 프로세스에서 쓰기 가능 여부까지 다시 검증하고, 경로 전환과 쓰기 사이에 다른 파일로 바뀐 경우에도 보호 규칙을 적용합니다. 저장 단계에서 검증 오류가 나면 YAML을 보존합니다. 적용이 실패하면 기존 writer를 계속 사용하고 저장된 설정의 적용 대기와 재시도를 표시합니다. 정지 상태에서의 검증을 통과한 경로도 실제 기동 시 권한이 바뀔 수 있으므로 시작 오류에 대상 경로와 원인을 표시합니다.

## Commit Plan

각 단위에서 회귀 테스트를 먼저 추가하고 예상한 이유로 실패하는지 확인합니다. 구현 후 해당 단위의 테스트와 검증을 통과하면 코드, 명세, README 및 계획 체크를 함께 커밋합니다.

### 1. `fix(accesslog): 접근 로그 정리 시 여유 공간 확보`

- `internal/accesslog/writer.go`의 `Write`와 `compact`에 크기와 기간의 정리 기준을 적용합니다. 작은 경과 시간마다 쓰기가 반복되는 경우도 줄입니다. 한도 트리거와 정리 목표를 구분하고 같은 디렉터리에서의 원자적 교체, 콘솔 순서 및 기존 JSON Lines 처리를 재사용합니다.
- `internal/accesslog/writer_test.go`에 `TestLogSizeCompactionLeavesHeadroom`, `TestLogAgeCompactionPrunesUpcomingExpirations`, `TestLogRetainsOversizedButAllowedEntry`, `TestLogRepairDoesNotPruneUnexpiredEntries`, `TestRepeatedWritesStayBelowCompactionThreshold`를 추가합니다. 기존 `TestLogRetentionBeforeAppend`는 정확히 한도에 닿았을 때 로그가 남는 검증은 유지하고, 정확히 한 줄만 제거한다는 기대값은 새 정책에 맞춥니다. 제어 가능한 시각과 작은 한도로 연속 추가에 따른 교체 횟수, 크기와 나이 동시 충족, 순서가 뒤섞인 이벤트 시각, 올바른 기존 및 새 줄 보존을 검증합니다. 교체 실패 뒤 원본, 파일 인덱스 및 다음 쓰기 재시도도 확인합니다.
- `docs/reqs/2026-11-26-init.md`의 로그 보존 규칙과 `README.md`의 접근 로그 절을 갱신합니다. 같은 시나리오에서 쓰기 양과 교체 횟수를 비교하고 회귀가 없으면 커밋합니다.

### 2. `feat(settings): General 탭의 접근 로그 설정 추가`

- `internal/settings/config.go`, `edit.go`, `store.go`에서 선택적 `logs` 모델, 기본값, 엄격한 YAML과 UI 입력 검증을 추가합니다. 유효한 최대 크기는 `int64` 바이트, 기간은 `time.Duration`으로 변환합니다. `ProxyFingerprint`는 로그 설정을 반영하고 기본 설정의 YAML/JSON 직렬화와 fingerprint는 기존과 같도록 확인합니다. `SettingsSchemaVersion`을 4로 올리고 기본값과 다른 로그 설정에는 스키마 4를 요구합니다. 등록 및 실행 중인 구버전 검사에 기존 경로를 재사용합니다. 구버전은 새 키를 읽을 수 있으려면 업그레이드가 필요하며, 저장된 커스텀 값을 제거해야 구버전으로 되돌릴 수 있습니다.
- `internal/accesslog/writer.go`, `internal/daemon/{server,reload}.go`에서 `Open`에 유효 옵션을 전달하고, 프로세스가 시작할 때 설정 스냅샷과 일치하는 writer를 게시합니다. 시작 재시도 또는 복구 스냅샷 선택은 리스너 설정과 동일한 경계를 사용합니다. 재시작 없는 적용은 기존 writer 객체를 유지하고, 다른 저장 위치의 검증과 인덱스 준비를 마친 뒤 최신 설정 확인과 리스너 변경 성공 뒤에 경로와 정책을 한 번에 교체합니다. 같은 경로의 크기와 기간 변경은 기존 인덱스를 재사용합니다. 진행 중인 핸들러도 교체 순간부터 새 writer 상태에 추가하며 `startup`과 `stop`은 실제 사용 경로에 정상 기록합니다. 적용 실패, 설정 경합, 종료 경합 때 후보 자원을 정리하고 기존 writer와 IPC 확인값을 보존합니다.
- `settings_lifecycle.go`, `settings_view.go`에서 `Log Settings` 편집을 기존 읽기, 저장, 적용 및 재시도 흐름에 연결합니다. `State.AppliedSettings`로 현재 버튼이 열 경로를 결정하고 저장할 세 필드와 함께 표시용 응답에 전달합니다. 기존 포트 롤백은 `Save All`에서 함께 저장한 로그 경로의 실제 적용 결과도 확인합니다.
- `cmd/kuri-launcher/settings_darwin.m`의 `build`에서 General의 마지막에 섹션과 세 필드, 폴더 선택, 오류, 저장 버튼을 추가합니다. About의 기존 버튼 행은 General의 새 섹션에 옮깁니다. `draft`, `applyResponse:`, `confirmClose:`의 Save All과 현재 로그 열기 동작에 필드를 연결합니다. 다른 탭의 미저장 입력을 유지합니다.
- `internal/settings/settings_test.go`와 `settings_lifecycle_test.go`에서 `TestLogSettingsDefaultsAndSchema`, `TestLogSettingsValidation`, `TestSaveLogSettingsChecksProxySchema`, `TestLogSettingsSaveAndApplyFailure`로 기존 YAML, 일부 누락, 커스텀 옵션, 버전과 fingerprint, 구버전 저장 차단, 잘못된 경로, 정지 상태 저장과 재실행, 적용 보류와 재시도를 검증합니다. `internal/accesslog/writer_test.go`의 `TestCustomLogFileCollisionPreservesContents`로 빈 파일과 정상 Kuri 로그를 이어 쓸 수 있고 외부 로그와 링크 대상은 원본 바이트가 유지되는지 검증합니다. `internal/daemon/reload_test.go`와 `daemon_test.go`의 `TestApplyLogSettingsWithoutRestart`, `TestApplyLogSettingsFailureKeepsActiveWriter`, `TestStopUsesAppliedLogDirectory`에서 포트, PID, 요청 순서, 파일 내용, 경합과 실패 경로를 확인합니다. `cmd/kuri-launcher/{settings_darwin_test.go,testdata/settings_payload.m}`의 `TestLogSettingsPayload`와 `TestLogSettingsUseAppliedDirectory`에서 payload, 폼과 탭 배치, 기본값, 오류, 대상 경로와 기존 두 동작을 검증합니다.
- `README.md`의 General, About과 접근 로그 안내, `docs/reqs/2026-11-27-enhanced-settings.md`의 탭 위치 및 새 설정, `docs/reqs/2026-11-26-init.md`의 기본 로그 위치 및 상한 설정을 갱신합니다. Go 검증과 macOS 앱 확인 후 커밋합니다.

## 성능과 사용성 검증

- 동일한 가짜 시계, 완전한 JSON Lines fixture, 고정 요청 수를 사용합니다. 축소한 용량에서 장시간 포화와 나이 경계 통과를 재현하고, 기본 100 MiB 경계에서는 소수의 요청으로 파일 교체를 확인합니다. 기존과 수정 빌드 모두 분리한 `HOME`과 로컬 모의 Kubernetes/HTTP 응답을 사용합니다. 배치 시작 상태를 동일하게 만들고, 유휴, 용량 직전, 용량 도달 후, 보관 기간 도달 후를 따로 비교합니다.
- 요청 수와 새 JSON Lines 바이트, 파일 교체 및 `Sync` 횟수, 기존 내용을 복사한 바이트, 요청 지연 p50/p95 및 CPU 시간을 비교합니다. 포화 fixture의 다음 256개 고정 크기 줄이 10% 여유 안에 드는 경우 교체를 256회에서 1회까지 줄이는 것을 자동 검증 목표로 삼습니다. macOS에서 Instruments File Activity 또는 `fs_usage`로 실제 파일 호출을 표본 확인합니다. 같은 Mac과 같은 부하로 에너지 지표를 반복 기록하고 macOS 논리 쓰기량, CPU 에너지, 수집할 수 있는 물리 디스크 측정을 구분합니다. [Apple 파일 시스템 측정](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/FileSystem/Articles/FileSystemCalls.html) [Apple File Activity](https://developer.apple.com/documentation/xcode/reducing-disk-writes.md)
- `CGO_ENABLED=1 go test ./... -count=1`, `CGO_ENABLED=1 go test -race ./... -count=1`, `go vet ./...`, `go build ./...` 및 `deploy/macos/build-app.sh <임시 경로>/kuri.app`을 실행합니다.
- macOS 앱에서 General의 최하단과 About을 각각 봅니다. 최소 창 크기, 긴 경로, Light/Dark, 탭 키 순서, 디렉터리 선택과 취소, 잘못된 수치, 종료 전 Save All/Discard/Cancel, 프록시 실행 및 정지 때 두 버튼, 다른 위치의 로그가 실제로 열리는지 확인합니다. 운영 중인 프록시, `~/.kuri` 및 LaunchDaemon 등록은 로컬 고정 부하 실험과 분리합니다.

## TODO

- [x] 공유 측정 기록, Apple 자료, 기존 요구사항 및 코드 확인
- [x] 로그 writer, 설정 및 macOS Settings의 기준 테스트 실행
- [x] planner 독립 검토, 기존 로그 파일 충돌 보호 추가 및 수정안 재검토
- [x] 계획 승인, 특히 보관 한도에 닿기 전 일부 로그를 제거하는 동작 확인
- [x] 정리 기준 회귀 테스트, 수정, 전후 계측과 첫 커밋
- [x] 로그 설정 모델, 런타임 적용, macOS Logs 섹션과 등록 호환성 검증
- [x] 두 로그 버튼, 오류, 재시도, 복합 저장과 경로별 파일 기록 확인
- [x] 전체 테스트, 앱 빌드, 수동 검증, 명세와 README 반영 후 두 번째 커밋

### 정리 동작 계측

| 시작 상태 | 새 로그 | 교체 횟수 | 로그 내용의 논리적 쓰기 |
| --- | ---: | ---: | ---: |
| 2 MiB 한도 직전, 256줄 | 76,544 B | 256회에서 1회 | 536,803,072 B에서 1,963,533 B |
| 100 MiB 한도 직전, 8줄 | 2,392 B | 8회에서 1회 | 838,860,048 B에서 94,373,669 B |

같은 JSON Lines와 고정 시각으로 기존 구현과 수정 구현에 기록했습니다. 파일 교체 여부와 파일 크기를 기준으로 쓰기량을 계산했습니다. 파일시스템 메타데이터와 SSD 쓰기량은 별도입니다.

같은 Mac에서 포화된 2 MiB 파일에 256줄을 추가하는 작업을 구버전과 수정 버전으로 세 번씩 번갈아 실행했습니다. 임시 파일을 준비한 뒤 쓰기 구간의 macOS `proc_pid_rusage` 카운터 차이와 `Writer.Write` 지연을 기록했습니다. 아래 수치는 세 실행의 중앙값입니다. [Apple CPU 에너지 카운터](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/recount.md)

| 지표 | 기존 | 수정 |
| --- | ---: | ---: |
| macOS 프로세스 논리적 쓰기 | 543,731,712 B | 6,213,632 B |
| 프로세스 CPU 에너지 | 0.360467 J | 0.018193 J |
| 프로세스 CPU 시간 | 464.92 ms | 9.58 ms |
| 쓰기 지연 p50 | 5.939 ms | 0.025 ms |
| 쓰기 지연 p95 | 6.287 ms | 0.049 ms |

Instruments File Activity에서도 128 KiB와 100 MiB 경계에 각각 8줄을 추가하는 사례의 파일 교체 호출이 합계 16회에서 2회로 줄었습니다. 로그 쓰기 벤치마크의 CPU 결과이며 SSD의 소비 전력은 계측하지 않았습니다.

별도 모의 시각 실험에서 유휴 구간의 쓰기는 양쪽 모두 0 B였습니다. 용량 여유가 있을 때는 양쪽 모두 교체 없이 추가했습니다. 각 로그가 1초 간격으로 보관 기한을 넘는 사례에서는 교체가 256회에서 1회로, macOS 논리적 쓰기가 12,075,008 B에서 4,255,744 B로 줄었습니다.

### 설정 동작 검증

- 임시 홈에서 번들 CLI로 프록시를 구동했습니다. 설정 저장 전후에 PID와 리스너를 유지한 채 요청을 보냈고, 새 로그와 종료 기록이 새 폴더에 추가되는 것을 확인했습니다. 이전 로그는 그대로 남았고 프록시를 다시 시작해도 새 경로가 적용됐습니다.
- AppKit 테스트에서 General 하단과 About의 배치, 18pt 간격, 폴더 선택과 취소, 잘못된 입력 보존, Save All, Discard Changes, Cancel 및 두 로그 버튼에 전달되는 경로를 확인했습니다. 최소 창 크기의 Light/Dark 화면과 경로, 크기, 기간 입력의 Tab 이동 순서를 확인했습니다.
- 전체 Go 테스트와 race 테스트, `go vet ./...`, `go build ./...`를 통과했습니다. macOS 앱에 arm64와 x86_64 CLI 및 런처가 포함되며 번들 CLI가 설정 스키마 4를 보고하는 것을 확인했습니다.

### 리뷰 반영

- 사용자 지정 경로의 기존 파일은 지원하는 Kuri 이벤트 구조를 검사합니다. 성공 요청의 연결 정보, 실패 사유, 시작 및 종료 필드와 알 수 없는 필드를 확인합니다. 저장 전에는 인덱스를 만들지 않고 검증만 수행합니다. 프록시는 별도로 검증하고 인덱스를 만듭니다. 형식이 일치하는 기존 로그를 이어 쓰며, 형식이 일치하지 않는 파일은 그대로 둡니다.
- 활성 로그 폴더의 이름을 바꾼 뒤 새 경로를 저장하면 로그 파일을 확인하고 기존 인덱스를 재사용합니다. 원래 디렉터리에서 파일만 사라지면 다음 기록에서 새 파일을 배타적으로 생성합니다. 다른 파일이 먼저 생긴 경우 원본을 보존합니다. 로그 설정 적용은 라우팅과 설정 잠금을 얻기 전에 writer를 기다리고, 최신 설정을 재확인한 뒤 리스너와 로그 설정을 반영합니다.
- About에서 초기화할 때나 여러 탭의 설정을 함께 저장할 때 로그 경로 검증이 실패하면 General의 로그 오류로 이동합니다. 다른 탭에 입력 중인 값은 유지하고, 같은 오류를 Network에 표시하지 않습니다.
