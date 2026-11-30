# v1.3.1 RC 북마크 편집과 메뉴 조작

## 현재 동작과 목표

- 북마크 추가 창에서 Name에 입력한 뒤 Tab을 누르거나 Context를 선택하면 다음 목록으로 이어지지 않습니다. `bookmarks_darwin.m`의 `openChoices:`는 버튼 동작에서 호출됩니다. `choose:forField:`는 하위 선택지를 비우고 비동기 조회만 시작합니다. 팝오버가 닫힐 때 다음 포커스를 지정하는 코드가 없습니다.
- 선택 목록은 검색 결과의 첫 행을 선택하고 방향키와 Return을 처리합니다. 포인터가 가리키는 행을 추적하지 않습니다.
- `statusitem_darwin.m`은 메뉴 막대 앱을 시작할 때 Edit 메뉴나 공통 편집 단축키를 설정하지 않습니다. `popover_darwin.m`에서 메뉴의 Cmd+Q와 Cmd+,를 처리하고 그 외 Command 이벤트는 AppKit으로 넘깁니다. 선택 목록과 Bookmarked Services 검색창을 포함해 모든 편집 가능한 입력창에서 Cmd+A/C/V/X가 작동하도록 합니다.
- `popover_darwin.m`은 포인터 진입 시 두 서비스 패널을 여는 메서드를 호출합니다. 160ms 대기는 닫기 경로에 있습니다. 열린 패널의 부모 행도 강조하므로 다른 행으로 이동하는 순간까지 강조가 남을 수 있습니다. 열림 지연은 입력 이벤트, 그리기, 데이터 요청을 구분해 재현합니다.
- `popover_darwin.m`의 `copyForward:`와 `copyRow:pasteboard:`는 복사한 항목에 `Copied`를 표시하고 1초 뒤 제목을 복원합니다. 두 서비스 메뉴 모두 0.5초로 바꿉니다. [북마크 요구사항](../reqs/2026-11-27-bookmark.md#menubar에-bookmark-추가)
- 북마크는 `bookmarks.yaml`에 ID와 순서를 저장합니다. 현재 복사 주소는 `http://`와 authority로 끝납니다. 기존 중복 기준은 Context, Namespace, Service, Port Name 네 값입니다. 경로가 다른 같은 대상도 기존 규칙에 따라 중복으로 처리합니다. [북마크 요구사항](../reqs/2026-11-27-bookmark.md)
- 정식 빌드 버전은 깨끗한 `release/vX.Y.Z` 태그에서 가져옵니다. 개발 빌드는 UTC 연도 네 자리, 분 단위인 `vX.Y.Z-rc{yyyymmddhhmm}`입니다. 요청에 명시한 충돌 우선순위에 따라 이 형식을 쓰고 목표 버전만 `v1.3.1`로 바꿉니다. [빌드 명세](../../README.md) / [버전 검증](../../deploy/macos/test_build_version.py)

## 구현과 Commit Plan

아래 경로는 저장소 루트 기준입니다. 각 단위는 관련 테스트를 먼저 추가해 예상한 실패를 확인하고, 구현 후 같은 테스트가 통과하면 커밋합니다. 이 계획의 체크 상태도 해당 코드와 함께 기록합니다.

1. `build(macos): 개발 빌드 목표 버전 v1.3.1 적용`
   - `deploy/macos/VERSION`의 값을 변경합니다. `deploy/macos/build-version.sh` 출력이 `v1.3.1-rc{yyyymmddhhmm}`인지 확인하고 `test_build_version.py`로 UTC 분 단위 개발 버전과 정식 버전을 회귀 검증한 후 커밋합니다.
2. `feat(bookmark): URI 경로 저장과 복사 주소 반영`
   - `internal/settings/bookmarks.go`의 Bookmark에 선택적 `uri_path`를 추가합니다. 누락된 값은 빈 문자열로 읽고 빈 값은 YAML에서 생략합니다. 저장 경계에서 양 끝의 공백 문자와 슬래시를 함께 제거하고 내부 문자열은 보존합니다. 경로를 저장한 파일은 알 수 없는 필드를 거부하는 v1.3.0에서 읽을 수 없습니다.
   - `settings_bookmarks.go`의 요청과 메뉴 응답에 연결합니다. 경로가 있을 때만 기존 복사 주소 뒤에 슬래시 하나와 경로를 붙입니다. `cmd/kuri-launcher/bookmarks_darwin.m`의 Port Name 아래에 `URI Path (optional)` 입력란을 두고 표에는 `Path` 열을 추가합니다. 빈 경로는 빈 셀, 나머지는 앞에 슬래시를 붙여 표시합니다. 창 크기, 표 열 너비 및 현재 입력 중인 텍스트 제출을 확인합니다.
   - `internal/settings/bookmarks_test.go`, `settings_bookmarks_test.go`, `cmd/kuri-launcher/{settings_darwin_test.go,testdata/settings_payload.m}`에 기존 YAML, 공백과 슬래시가 섞인 입력, 빈 경로, 중첩 경로, 메뉴 복사 결과, 표 표시 사례를 추가합니다. 예시 테스트는 `TestBookmarkURIPathRoundTrip`과 `TestBookmarkMenuURIPath`입니다. README의 북마크 안내를 갱신하고 검증 후 커밋합니다.
3. `feat(bookmark): 저장된 북마크 더블클릭 편집 지원`
   - `cmd/kuri-launcher/bookmarks_darwin.m`에서 유효한 행을 더블클릭하면 같은 입력 폼을 `Edit Bookmark Item`과 `Save changes`로 엽니다. 여섯 값을 즉시 복원합니다. 저장된 상위 값으로 목록을 조회하며 초기화 중에는 자동으로 목록을 열지 않습니다. 상위 값 변경 시에만 하위 선택을 초기화합니다. 예전 kubeconfig나 더 이상 조회할 수 없는 대상의 값은 화면에 보존합니다. 현재 목록에서 새 대상을 선택하거나 Name과 URI Path를 수정할 수 있습니다.
   - `settings_bookmarks.go`에서 편집 요청의 원래 행과 새 값을 받습니다. 대상과 포트를 유지하는 편집은 기존 kubeconfig 경로를 보존하고 Kubernetes 조회 없이 저장합니다. 대상이나 포트를 바꾸면 추가와 같은 kubeconfig 및 포트 검증을 적용합니다. `internal/settings/bookmarks.go`의 기존 잠금 내에서 ID가 같은 최신 행을 원래 값과 비교한 뒤 현재 위치에 저장합니다. 다른 편집이 진행됐거나 행을 삭제했으면 다시 열도록 안내합니다. 같은 행은 중복 검사에서 제외합니다. 중복 및 검증 오류가 나면 기존 값을 보존합니다. 변경 없이 저장해도 정상 종료하며 저장 성공 시 변경 통지와 목록 갱신을 재사용합니다.
   - 위 Go 및 AppKit 테스트 파일에 `TestUpdateBookmarkPreservesIDAndOrder`, `TestEditBookmarkDialog`를 추가합니다. 행 복원, 대상 변경, Kubernetes 조회 실패 중 이름 및 경로 수정, 취소, 중복, 동시 수정과 삭제, 저장 실패, 재열기와 메뉴 반영을 검증합니다. README 사용법과 함께 커밋합니다.
4. `fix(bookmark): 키보드 이동과 선택 목록 강조 수정`
   - `cmd/kuri-launcher/bookmarks_darwin.m`에서 Name, Context, Namespace, Service, Port Name, URI Path, Cancel, 확인 버튼 순으로 Tab과 Shift+Tab을 연결합니다. 선택 상자로 이동하면 검색창을 엽니다. 선행 값이 없거나 조회가 실패한 선택 상자 및 비활성 버튼은 건너뜁니다. 열린 목록에서 Tab 이동 자체는 값을 확정하지 않습니다. 클릭 또는 Return으로 확정하면 다음 컨트롤로 이동합니다. Tab이나 선택 확정으로 이동할 목록을 아직 조회 중이면 현재 요청의 응답에서 이어갑니다. 뒤로 이동하거나 포커스를 옮기거나 창을 닫은 뒤에는 늦은 응답이 포커스를 되돌리지 않게 합니다. 실패하면 기존 오류를 표시하고 재선택할 수 있게 합니다.
   - 선택 목록에서 포인터 이동과 방향키가 같은 활성 행을 사용하도록 합니다. 검색, 스크롤, 행 바깥 이동 후에도 실제 행과 강조가 맞는지 확인합니다. 기존 검색, 방향키, Return, Esc, 한글 조합을 유지합니다.
   - 기존 AppKit fixture와 Go 테스트에서 `TestBookmarkEditorKeyboardNavigation`, `TestBookmarkChoiceHover`로 양방향 이동, 빈 결과, 지연 응답, 포인터 강조와 항목 선택을 검증한 후 커밋합니다.
5. `fix(macos): 텍스트 입력창 편집 단축키 지원`
   - `cmd/kuri-launcher/statusitem_darwin.m`에 편집 단축키를 한 곳에서 처리하는 경로를 추가합니다. `shortcuts_darwin.h`의 기존 키 판정을 재사용해 Cmd+A/C/V/X를 이벤트 창의 활성 편집기에 전달합니다. 전체 선택, 복사, 붙여넣기, 잘라내기는 AppKit의 표준 텍스트 동작을 사용합니다. 편집 가능한 입력창이 포커스를 가졌을 때만 처리합니다. Cmd+W와 Cmd+Q, Cmd+,로 설정 열기, 검색 탐색 및 다른 키 조합은 기존 경로로 전달합니다.
   - `cmd/kuri-launcher/popover_darwin.m`에서 호버로 열린 Bookmarked Services 패널의 검색창을 클릭하거나 키보드로 포커스를 옮기면 해당 패널의 편집기가 이벤트를 받는지 확인합니다. 필요한 경우 패널의 포커스 진입을 수정합니다. 호버만으로 기존 포커스를 가져오지 않습니다. `bookmarks_darwin.m`의 선택 목록 검색창도 같은 단축키 경로를 사용합니다.
   - `settings_darwin_test.go`와 `testdata/settings_payload.m`에 `TestTextInputEditingShortcuts`를 추가합니다. 호버로 연 패널에서 검색창을 클릭하고, 대상 창 번호가 포함된 키 이벤트를 앱의 공통 이벤트 경로로 보냅니다. 같은 방식으로 선택 목록 검색창, 북마크 추가 및 편집 창의 Name과 URI Path, Kubernetes 컨텍스트 별칭, Network의 도메인과 숫자 입력을 검증합니다. 선택 범위, 입력값, 클립보드와 검색 결과를 확인합니다. 시스템 클립보드는 격리한 세션에서 사용하거나 검증 전후에 보존합니다. 영문과 한글 입력 소스에서 기존 앱 단축키와 파일 열기/저장 창의 기본 편집 동작도 확인한 후 커밋합니다.
6. `fix(macos): 메뉴 막대 항목과 하위 메뉴의 즉시 호버 전환`
   - `cmd/kuri-launcher/popover_darwin.m`에서 실제 포인터 진입 이벤트로 이전 강조 해제와 다음 행 강조를 같은 이벤트 안에 적용합니다. Bookmarked Services와 Recent Services 전환 시 새 패널을 즉시 표시하고, 북마크 데이터 조회는 패널 표시 후에 진행합니다. 부모 행과 자식 패널 사이의 간격을 건너는 동안 닫기를 유예합니다. 이전 닫기 예약이 새 패널을 닫지 않게 하고 키보드 이동과 클릭을 유지합니다. 포인터가 메뉴 밖으로 벗어나도 북마크 검색에 입력하는 동안에는 검색창을 유지합니다.
   - 같은 AppKit fixture와 Go 테스트에서 `TestServiceMenuImmediateHover`로 부모 행 간 왕복, 일반 행으로 이동, 자식 패널과 부모 행 사이 이동, 메뉴 밖에서 검색 포커스 유지, 늦은 응답과 이전 타이머 실행을 확인합니다. 실제 마우스로 빠르게 오갈 때 첫 표시와 강조를 확인한 후 커밋합니다.
7. `fix(macos): 서비스 주소 복사 피드백 0.5초로 단축`
   - `cmd/kuri-launcher/popover_darwin.m`의 `copyForward:`와 `copyRow:pasteboard:`가 같은 500ms 값을 사용하도록 합니다. 클립보드에 쓰기가 성공하면 `Copied`를 표시하고 0.5초 뒤 현재 항목의 제목을 복원합니다. 같은 행을 다시 복사하면 마지막 복사부터 0.5초를 셉니다. 두 메뉴에서 항목 ID별로 피드백을 관리합니다.
   - `settings_darwin_test.go`와 `testdata/settings_payload.m`에 `TestServiceCopyFeedbackDuration`을 추가하고 기존 북마크 메뉴 테스트의 1.1초 대기를 갱신합니다. 두 메뉴에서 클릭 직후 URL과 `Copied`를 확인합니다. 0.5초 이전에도 표시되고 기존 1초 이전에 원래 제목으로 돌아오는지 여유를 두고 검사합니다. 연속 복사, 검색 필터 전환과 키보드 복사도 확인합니다. `docs/reqs/2026-11-27-bookmark.md`의 피드백 표시 시간을 코드와 함께 갱신하고 커밋합니다.

## 검증과 TODO

- [x] 최초 요청 일곱 항목과 기존 버전, 중복 규칙 확인
- [x] 추가 요청 두 항목과 현재 입력창, 복사 피드백 경로 확인
- [x] 최신 계획 독립 검토
- [x] 계획 승인
- [x] 목표 버전 변경 및 버전 테스트
- [x] URI Path 저장, 표 표시, 복사 URL 검증
- [x] 더블클릭 편집, 기존 항목 호환성, 오류 시 원본 보존 검증
- [x] 순방향과 역방향 이동, 선택 직후 포커스, 선택 행 강조 검증
- [x] 앱 전체 입력창의 Cmd+A/C/V/X와 기존 단축키 검증
- [x] 메뉴 행과 두 패널의 즉시 전환, 패널 사이 이동 검증
- [x] 두 서비스 메뉴의 0.5초 복사 피드백과 연속 복사 검증
- [x] 각 단위의 README 및 작업 기록 반영과 커밋
- [x] macOS에서 `CGO_ENABLED=1 go test ./... -count=1`, `CGO_ENABLED=1 go test -race ./... -count=1`, `go vet ./...`, `go build ./...`, `python3 -m unittest discover -s deploy/macos -p test_build_version.py` 실행
- [x] `deploy/macos/build-app.sh`의 사용법에 맞춰 RC 앱을 빌드하고 번들 버전을 확인합니다. 격리한 테스트 설정과 kubeconfig로 추가, 수정, 재실행 후 복사까지 확인합니다. 실제 포인터와 키 입력을 확인할 수 없으면 자동으로 확인한 범위와 남은 항목을 구분해 기록합니다.


## 실행 확인

- 전체 Go 테스트와 race 검사, `go vet ./...`, `go build ./...`, macOS 버전 스크립트 테스트 3개를 통과했습니다.
- `dist/v1.3.1-rc/kuri.app`의 `KuriVersion`은 `v1.3.1-rc202611300244`, `CFBundleShortVersionString`은 `1.3.1`입니다. CLI와 런처에 `arm64`와 `x86_64` 실행 파일이 모두 포함됐습니다.
- 격리한 홈과 모의 Kubernetes API에서 번들 CLI를 여러 번 실행했습니다. 목록 조회, 북마크 추가, 경로 정규화, Kubernetes 조회 없이 이름과 경로 수정, 포트 변경, 재조회와 메뉴 URL을 확인했습니다.
- AppKit에서 실제 대상 창 번호가 있는 합성 이벤트로 탭, 선택 후 포커스, 키보드 편집과 메뉴 전환을 검증했습니다. 복사 및 잘라내기 검증에는 테스트 전용 클립보드를 사용했습니다. 화면이 잠겨 있어 물리 키보드와 포인터, macOS 파일 열기/저장 창의 실제 입력은 검증 범위에서 빠졌습니다.
