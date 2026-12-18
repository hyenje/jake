# 공통 ROS 인터페이스

[응용 기능 책임 및 인터페이스 규격](../APPLICATION_INTERFACE_RULES.md)을 따른다.
필드·자료형·상수의 정본은 이 패키지의 `.action`, `.srv`, `.msg` 파일이다.
아래 표와 모듈별 명세는 통신 경로와 동작 의미를 설명하며 별도 타입 정의를 만들지 않는다.
타입은 `CMakeLists.txt`의 `rosidl_generate_interfaces`에 등록한다.

## 음성 연결

| 방향 | 방식·이름 | 타입 정본 | 역할 |
|---|---|---|---|
| Agent → STT → Agent | Service `/malbut/speech/session_control` | [ControlSpeechSession](srv/ControlSpeechSession.srv) | 호출어 없는 청취 세션의 시작·종료·생존 조회 |
| 홈캠 미디어 → STT → 홈캠 미디어 | Service `/malbut/speech/web_talk_control` | [ControlWebTalk](srv/ControlWebTalk.srv) | 웹 말하기 중 입력 차단·갱신·종료. 입력 및 이전 인식 결과 차단 후 접수 응답 |
| STT → Agent | Topic `/malbut/speech/input_status` | [SpeechInputStatus](msg/SpeechInputStatus.msg) | 발화 시작, 인식 실패·필터링, 사용자의 대화 종료 요청 |
| Agent → STT | Topic `/malbut/speech/end_dialogue` | `std_msgs/msg/String` | 일반 대화에서 Agent가 종료 의도를 판단하면 원래 발화 ID를 발행하고 종료 안내를 한 번 재생 요청한다. STT는 해당 답변을 기다리고 있을 때만 호출어 대기로 복귀한다. QoS는 reliable·transient local이며 최신 ID 한 건을 유지한다. |
| STT → Agent | Topic `/malbut/speech/transcript` | [SpeechTranscript](msg/SpeechTranscript.msg) | 최종 인식 문장과 발화·세션 ID |
| STT → Agent → STT | Service `/malbut/speech/classify_addressee` | [ClassifySpeechAddressee](srv/ClassifySpeechAddressee.srv) | 일반 대화의 수신 대상 판정 |
| Agent → Manager | Topic `/malbut/speech/response` | [SpeechRequest](msg/SpeechRequest.msg) | 대화·알림 발화, 재생·요청 ID, 소유 미션의 하위 `owner_goal_id` |
| Agent·STT → Manager | Service `/malbut/speech/playback_control` | [ControlSpeechPlayback](srv/ControlSpeechPlayback.srv) | 개별 재생 제어·전체 중단과 접수 여부 |
| Manager → Agent·STT | Topic `/malbut/speech/playback_status` | [SpeechPlaybackStatus](msg/SpeechPlaybackStatus.msg) | 접수(`accepted`)와 TTS의 실제 재생 상태. 정상 완료는 `finished` |
| Manager → TTS | Topic `/malbut/tts/request` | [SpeechRequest](msg/SpeechRequest.msg) | 검증된 발화의 실행 |
| Manager → TTS | Service `/malbut/tts/playback_control` | [ControlSpeechPlayback](srv/ControlSpeechPlayback.srv) | 하위 재생 제어 |
| TTS → Manager | Topic `/malbut/tts/playback_status` | [SpeechPlaybackStatus](msg/SpeechPlaybackStatus.msg) | 실제 재생 시작·중단·완료·실패 |

`SpeechInputStatus.ENDED`는 일반 대화 또는 순찰 중 일상 대화에서 사용자가 직접 종료를 요청한 발화의 ID를 담는다. Agent는 해당 대기를 정리하고 “대화 종료할게요.”를 한 번 재생 요청한다. 종료 안내는 원래 발화의 후속 청취를 열지 않는다.

`SpeechInputStatus`의 빈 `session_id`는 일반 대화이며, `STARTED`·`FAILED` 모두
비어 있지 않은 `utterance_id`를 사용한다. 빈 최종 인식 결과는 전사나 `FAILED` 없이
호출어 대기로 돌아간다. 최종 인식 중 예외가 발생하면 같은 발화 ID의 `FAILED`를
전달하고 실패 안내를 기다리는 동안 새 입력을 차단한다. Agent는 최신 `STARTED`와
일치하는 `FAILED`에만 한 번, 추가 대화 판단 LLM 호출이나 대화 메모리 기록 없이
“잘 알아듣지 못했어요. 다시 제이크라고 불러 주세요.”를 기존 `SpeechRequest`로 발행한다.
이 안내는 원래 `utterance_id`를 `request_id`로 사용하고 항상 `interim=false`다.
같은 요청의 최종 `finished`·`failed`·`stopped`가 도착하면 `playing` 이전의 종료라도
호출어 대기로 돌아간다. 실패 안내 대기 시작 후 45초 동안 같은 요청의 최종 종료가
없으면 이 안내의 입력 차단만 해제하며, 실제 재생 중 입력 차단과 잔향 차단은 유지한다.
안내 뒤에는 호출어 없는 후속 발화를 받지 않는다. 오래된 발화·중복 실패 상태는
이 일반 대화 안내에서 제외한다. 기존 필드와 타입은 그대로 사용한다.

호출어 감지 뒤 알림음의 잔향 차단이 끝난 시점부터 `start_timeout_s`(기본 5초) 안에
유효한 발화 시작이 없으면 전사나 안내 음성 없이 호출어 대기로 돌아간다.
비어 있지 않은 `session_id`는 Agent 주도 청취 세션이 소유하며, 세션 전체의
`FAILED`에는 빈 `utterance_id`를 허용한다. AEC가 있는 일반 끼어들기로
기존 답변을 일시정지한 경우에는 `STARTED`를 전달하되 최종 인식 실패의 `FAILED`를
보내지 않아 안내가 일시정지된 TTS 뒤에 쌓이지 않도록 하며, 기존 일시정지·수신 대상
판정·다음 발화 처리를 유지한다.

`SpeechRequest.interim`과 `SpeechPlaybackStatus.interim`은 기본값이 `false`인 `bool`이다.
Agent는 최종 답변을 준비하는 중의 지연·재시도 안내에만 `true`를 지정하고, TTS는 해당
요청의 모든 재생 상태에 같은 값을 전달한다. 일반 호출어 대화는 전사 하나를 전달한
시점부터 새 입력을 차단한다. 같은 요청의 `interim=false`인 재생이 완료·실패·중단되면
호출어 대기로 돌아간다. 중간 안내와 다른 요청의 종료는 이 차단을 해제하지 않는다.

`SpeechRequest.request_id`는 같은 사용자 요청의 진행 안내와 최종 답변을 묶는다.
빈 값이면 기존 독립 재생을 유지하며, 지정할 때는 공백뿐인 값 없이 최대 256자를
사용한다. Agent는 원래 발화 ID를 전달한다. 최종 답변 접수 시 TTS는 같은 요청의
아직 재생하지 않은 진행 안내를 `stopped`로 취소하고, 이미 재생·일시정지 중인
음성은 유지한다. 각 발화의 `playback_id`는 계속 고유하며 상태 연결에 사용한다.
`SpeechPlaybackStatus.request_id`에도 이 값을 전달하므로 STT는 재생 전 실패를 포함해
자신이 전달한 발화의 최종 종료를 확인할 수 있다.

## 날씨 조회

Manager가 `/malbut/weather/get`으로 받은 `WeatherState.valid_at`은 현재 실황의 관측 시각이다.
`WeatherForecast`의 일별 대표 날씨·최대 강수확률은 하루 전체 기준이다. 시간별 값이 있으면 두 배열에
각각 24개가 담긴다. 기상청의 14시 강수형태는 13~14시 예보이므로 현지 날짜의 배열 인덱스 13에 들어간다.
시간별 정보가 없는 일별 결과는 두 배열이 비어 있다. 이 필드를 배포할 때는 날씨 서버와 Manager가 동일한
`malbut_interfaces` 빌드를 사용해야 한다.

## 동작 명세

- [STT 명세](../malbut_stt/docs/stt_agent.md) · [TTS 명세](../malbut_tts/docs/tts_agent.md): 각 노드의 입출력과 음성 처리.

계약 변경 시 영향받는 발행·수신 노드와 동작 명세, `malbut_test`의 대응 파일을 함께
갱신한다. 필드·상수는 ROS 정의에서 바꾸고 문서에 독립된 규격을 추가하지 않는다.
`interim`과 `request_id` 추가는 ROS 메시지의 wire 타입 변경이다. `malbut_interfaces`와
영향받는 모든 발행·수신 패키지(Agent·STT·TTS·모니터)를 같은 정의로 함께 재빌드하고
실행 중인 노드를 모두 재시작해야 한다. 기본값을 사용해도 이전 타입과 혼용하지 않는다. 이전 빌드·검증
snapshot을 변경된 타입의 검증 결과로 간주하지 않으며, 실제 로봇 동작은 별도로 확인한다.
