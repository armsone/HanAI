# 골프 샷 누락 교훈의 한양 이관 (0.5.0)

NasFinder 앱의 골프 영상 편집에서 확인된 샷 누락 원인 가운데 한양 공유 코어에 해당하는 것만 옮겼다.
원본 영상·시각·파일 정보는 사용하지 않았고 fixture는 합성 상대 초 단위 수치만 쓴다.
아래 수치는 근거 기반 편집 정책이며 학습된 검출 정확도나 실제 기기 개선을 뜻하지 않는다.

## 한양 코어에 해당한 문제

`VideoHighlightSelector`(0.4.0)는 점수 순 greedy 선택과 `frameCount` 상한, 30초 안의 근접 중복 억제,
앞 1초·뒤 2초 문맥, 6초 구간 상한, 총 길이 예산 축소를 쓴다. 이 구간을 골프 샷 편집에 쓰면

- 같은 촬영 위치의 두 번째 퍼팅은 화면이 비슷해 근접 중복으로 빠지고,
- 약하거나 클릭이 아닌 소리 뒤의 무음 실제 스트로크, 연습 스윙 뒤의 무음 스트로크는 뒤 2초 문맥 밖으로 잘리며,
- 예산이 부족하면 가장 덜 선호되는 동작 문맥이 줄거나 빠진다.

NasFinder의 "가장 강한 근거/상위 N개만 선택" 결함과 같은 구조라 공유 코어 수정 대상으로 판단했다.

## 적용한 최소 수정

`select(…, protectedActions:)` 선택형 입력과 `VideoProtectedAction`을 Swift/Kotlin에 같은 의미로 추가했다.
앞 2.5초, `isLoud && isSharpTransient`이면 뒤 3.5초, 아니면 뒤 6.0초를 보존하고, 2.0초 이하 간격은 최대 18초까지 병합한다.
보호 구간은 프레임 수·근접 중복·예산으로 제외하거나 줄이지 않는다. 기본값 `[]`은 0.4.0 결과와 같다.
상세 계약은 `docs/architecture.md` 3.9, 검증 사례는 `Fixtures/video/protected-actions.json`이다.

## 코어에 넣지 않은 앱 책임

| NasFinder 결함 | 판단 |
| --- | --- |
| 초안 재로딩 때 저장된 분석이 사라져 앞부분만 선택 | 앱 저장·복원 문제. 한양은 상태를 저장하지 않는다. |
| 길이·음악 박자 맞춤이 고정 시작 구간을 줄여 스트로크 제거 | 앱 편집 단계 문제. 한양은 음악·저장·UI를 다루지 않는다. 앱은 `protectedActionIndices`가 있는 구간을 줄이지 않아야 한다. |
| 소리 크기·날카로움 판정 | adapter 책임. `AudioImpactClassifier` 등 앱 근거로 `isLoud`/`isSharpTransient`를 정해 넘긴다. |

골프 실시간 촬영 정책(`GolfSwingFusionPolicy`, `GolfPuttFusionPolicy`)과 `AudioImpactClassifier` 임계값은 바꾸지 않았고
골프 모델 계보도 0.7.0 그대로다. 한클립·NasFinder 앱 적용과 설치는 이번 범위가 아니다.
