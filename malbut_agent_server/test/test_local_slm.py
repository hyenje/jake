"""Unit tests for local SLM client, addressee, fast-path router, and offline fallback."""

from datetime import datetime, timezone
from types import SimpleNamespace
from zoneinfo import ZoneInfo

import pytest

from malbut_agent_server.config import Settings
from malbut_agent_server.conversation import ConversationSnapshot, SQLiteConversationStore
from malbut_agent_server.factory import build_orchestrator
from malbut_agent_server.local_slm import (
    LOCAL_SLM_OFFLINE_PROVIDER,
    LOCAL_SLM_ROUTER_PROVIDER,
    LocalSLMClient,
    classify_addressee_local,
    is_loopback_http_url,
    resolve_offline_local_slm,
    route_speech_fast_path,
)
from malbut_agent_server.memory import SQLiteMemoryStore
from malbut_agent_server.orchestration import local_clock_reply, local_greeting_reply
from malbut_agent_server.orchestrator import AgentOrchestrator
from malbut_agent_server.providers.base import AgentProvider, ProviderError
from malbut_agent_server.providers.openai_responses import OpenAIResponsesProvider
from malbut_agent_server.safety import SafetyPolicy
from malbut_agent_server.schemas import (
    AgentDecision,
    ProviderResult,
    RobotState,
    SpeechAgentRequest,
)
from malbut_agent_server.speech_addressee import SpeechAddresseeClassifier
from malbut_agent_server.speech_mission_policy import configure_speech_missions
from malbut_agent_server.tools import SPEECH_MISSION_TOOLS


def _fake_completion(text: str):
    return {'choices': [{'message': {'content': text}}]}


def _speech_request(
    utterance: str,
    *,
    locations=('거실', '주방', '안방', '충전소'),
    navigation_confirmation: str = '',
    mapping_name_requested: bool = False,
) -> SpeechAgentRequest:
    return SpeechAgentRequest(
        request_id='req-1',
        user_id='owner',
        conversation_id='conv-1',
        turn_id='turn-1',
        utterance=utterance,
        robot_state=RobotState(),
        available_tools=SPEECH_MISSION_TOOLS,
        navigation_locations=locations,
        navigation_confirmation=navigation_confirmation,
        mapping_name_requested=mapping_name_requested,
    )


def _snapshot(turns=()):
    return ConversationSnapshot(
        session=SimpleNamespace(user_id='owner', status='active'),
        turns=tuple(
            SimpleNamespace(user_content=u, assistant_content=a) for u, a in turns
        ),
        summary=None,
    )


class _RecordingCloudProvider(AgentProvider):
    name = 'openai-stub'
    model = 'gpt-test'

    def __init__(self, *, error=None, reply_text='클라우드 답변입니다.'):
        self.error = error
        self.reply_text = reply_text
        self.calls = 0

    def complete(self, request, memories, conversation_turns, tools, conversation_summary=None):
        del request, memories, conversation_turns, tools, conversation_summary
        self.calls += 1
        if self.error is not None:
            raise self.error
        return ProviderResult(
            decision=AgentDecision(type='message', message=self.reply_text),
            provider=self.name,
            model=self.model,
            latency_ms=50.0,
        )


def _make_orchestrator(cloud_provider, local_slm, *, router=True, offline=True):
    orch = AgentOrchestrator(
        provider=cloud_provider,
        memory_store=SQLiteMemoryStore(':memory:'),
        conversation_store=SQLiteConversationStore(':memory:'),
        safety_policy=SafetyPolicy(),
        local_slm=local_slm,
        local_slm_router_enabled=router,
        local_slm_offline_enabled=offline,
    )
    configure_speech_missions(orch)
    return orch


def test_loopback_url_validation_blocks_remote_hosts():
    assert is_loopback_http_url('http://127.0.0.1:8081')
    assert is_loopback_http_url('http://localhost:8081')
    assert is_loopback_http_url('http://[::1]:8081')
    assert not is_loopback_http_url('https://127.0.0.1:8081')
    assert not is_loopback_http_url('http://192.168.1.10:8081')
    assert not is_loopback_http_url('http://example.com:8081')
    with pytest.raises(ValueError):
        LocalSLMClient(base_url='http://192.168.1.10:8081')


def test_local_slm_circuit_breaker_opens_and_recovers():
    now = [100.0]
    calls = []

    def transport(url, payload, timeout_s):
        calls.append((url, timeout_s))
        if len(calls) <= 2:
            raise TimeoutError('connection timed out')
        return _fake_completion('addressed')

    client = LocalSLMClient(
        failure_threshold=2,
        recovery_timeout_seconds=10.0,
        transport=transport,
        clock=lambda: now[0],
    )
    assert client.complete_grammar(system='s', user='u', grammar='root ::= "addressed"') is None
    assert client.health()['state'] == 'closed'
    assert client.complete_grammar(system='s', user='u', grammar='root ::= "addressed"') is None
    assert client.health()['state'] == 'open'
    # Circuit open: skips transport completely without waiting.
    assert client.complete_grammar(system='s', user='u', grammar='root ::= "addressed"') is None
    assert len(calls) == 2
    # After recovery cooldown, half-open probe succeeds and closes circuit.
    now[0] += 11.0
    assert client.health()['state'] == 'half_open'
    res = client.complete_grammar(system='s', user='u', grammar='root ::= "addressed"')
    assert res is not None and res[0] == 'addressed'
    assert client.health()['state'] == 'closed'


def test_addressee_uses_local_slm_first_and_falls_back_to_openai():
    cloud_calls = []
    local_responses = ['not_addressed', TimeoutError('local busy')]

    def local_transport(url, payload, timeout_s):
        item = local_responses.pop(0)
        if isinstance(item, Exception):
            raise item
        return _fake_completion(item)

    def cloud_transport(url, headers, payload, timeout_s):
        cloud_calls.append(url)
        return {
            'status': 'completed',
            'output': [{
                'type': 'message', 'role': 'assistant', 'status': 'completed',
                'content': [{'type': 'output_text', 'text': '{"decision":"addressed"}'}],
            }],
        }

    local_client = LocalSLMClient(transport=local_transport, failure_threshold=5)
    cloud_provider = OpenAIResponsesProvider(
        api_key='test-key', model='gpt-test', transport=cloud_transport,
    )
    clf = SpeechAddresseeClassifier(cloud_provider, local_slm=local_client, local_timeout_seconds=0.5)
    snap = _snapshot([('안녕', '안녕하세요!')])

    # Local succeeds -> cloud is never called.
    assert clf.classify('철수야 이리 와봐', snap) == 'not_addressed'
    assert cloud_calls == []

    # Local times out -> falls back to OpenAI cleanly.
    assert clf.classify('잠깐 멈춰', snap) == 'addressed'
    assert len(cloud_calls) == 1


@pytest.mark.parametrize('utterance', [
    '거실로 가지 마',
    '멈추지 마 계속 해',
    '거실에 갈 수 있어?',
    '만약 주방에 가면 얼마나 걸려?',
    '거실 갔다가 주방으로 가줘',
    '앞에 뭐가 보여?',
    '오늘 수원 날씨 어때?',
    '홈캠 켜져 있어?',
    '새 지도 만들어줘',
    '왼쪽으로 조금만 돌아줘',
    '내일 아침에 순찰해줘',
])
def test_fast_path_prefilter_defers_traps_and_complex_turns_to_cloud(utterance):
    called = []

    def must_not_call(*args, **kwargs):
        called.append((args, kwargs))
        return _fake_completion('stop')

    client = LocalSLMClient(transport=must_not_call)
    req = _speech_request(utterance)
    assert route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS) is None
    assert called == [], f'Prefilter should have deferred {utterance!r} directly to cloud'


@pytest.mark.parametrize('utterance,label,expected_tool,expected_args', [
    ('멈춰', 'stop', 'cancel_voice_mission', {}),
    ('따라오지 마', 'stop', 'cancel_voice_mission', {}),
    ('나 따라와', 'follow', 'request_follow_person', {}),
    ('가볍게 순찰해줘', 'patrol:light', 'request_patrol', {'thoroughness': 'light'}),
    ('집 한 바퀴 순찰해줘', 'patrol:normal', 'request_patrol', {'thoroughness': 'normal'}),
    ('구석구석 순찰해줘', 'patrol:thorough', 'request_patrol', {'thoroughness': 'thorough'}),
    ('거실로 가줘', 'nav:거실', 'request_navigation', {'location': '거실'}),
    ('현재 위치 잡아줘', 'reloc:auto', 'request_relocalization', {'method': 'auto'}),
    ('로봇 복구해줘', 'recovery', 'request_recovery', {}),
    ('수동 조작 켜줘', 'manual', 'request_manual_control', {}),
])
def test_orchestrator_fast_path_routes_simple_commands_through_safety_policy(
    utterance, label, expected_tool, expected_args,
):
    cloud = _RecordingCloudProvider()
    local_client = LocalSLMClient(transport=lambda u, p, t: _fake_completion(label))
    orch = _make_orchestrator(cloud, local_client)
    try:
        session = orch.conversation_store.resume_or_create('owner')
        req = SpeechAgentRequest(
            request_id='req-fp',
            user_id='owner',
            conversation_id=session.conversation_id,
            turn_id='turn-fp',
            utterance=utterance,
            robot_state=RobotState(),
            available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '주방', '안방', '충전소'),
        )
        result = orch.handle(req)
        assert cloud.calls == 0
        assert result.provider_result.provider == LOCAL_SLM_ROUTER_PROVIDER
        assert result.decision.type == 'tool_call'
        assert result.decision.tool_name == expected_tool
        assert result.decision.arguments == expected_args
        assert result.safety.allowed is True
    finally:
        orch.close()


def test_orchestrator_fast_path_cloud_label_falls_through_to_cloud():
    cloud = _RecordingCloudProvider(reply_text='화장실은 지도에 없어요.')
    local_client = LocalSLMClient(transport=lambda u, p, t: _fake_completion('cloud'))
    orch = _make_orchestrator(cloud, local_client)
    try:
        session = orch.conversation_store.resume_or_create('owner')
        req = SpeechAgentRequest(
            request_id='req-cloud',
            user_id='owner',
            conversation_id=session.conversation_id,
            turn_id='turn-cloud',
            utterance='화장실로 가줘',
            robot_state=RobotState(),
            available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '주방'),
        )
        result = orch.handle(req)
        assert cloud.calls == 1
        assert result.provider_result.provider == 'openai-stub'
        assert result.decision.message == '화장실은 지도에 없어요.'
    finally:
        orch.close()


def test_orchestrator_offline_uses_regex_first_then_local_slm_for_natural_commands_and_replies():
    cloud = _RecordingCloudProvider(error=ProviderError('network unreachable'))
    responses = [
        'ACTION: patrol:normal\nREPLY: 집을 한 바퀴 둘러볼게요.',
        'ACTION: reply\nREPLY: 인터넷이 연결되어 있지 않아 날씨를 확인할 수 없어요.',
    ]
    local_calls = []

    def local_transport(url, payload, timeout_s):
        local_calls.append(payload['messages'][1]['content'])
        return _fake_completion(responses.pop(0))

    local_client = LocalSLMClient(transport=local_transport)
    # Disable fast-path router so we exercise the cloud outage -> offline fallback path directly.
    orch = _make_orchestrator(cloud, local_client, router=False, offline=True)
    try:
        session = orch.conversation_store.resume_or_create('owner')

        # 1) Emergency stop still handled by 0ms deterministic regex (local SLM not called).
        res_stop = orch.handle(SpeechAgentRequest(
            request_id='req-stop', user_id='owner', conversation_id=session.conversation_id,
            turn_id='turn-stop', utterance='멈춰', robot_state=RobotState(),
            available_tools=SPEECH_MISSION_TOOLS, navigation_locations=('거실', '충전소'),
        ))
        assert res_stop.provider_result.provider == 'malbut-offline-safety'
        assert res_stop.decision.tool_name == 'cancel_voice_mission'
        assert local_calls == []

        # 2) Natural phrasing missed by regex -> handled by local SLM offline tool proposal.
        res_patrol = orch.handle(SpeechAgentRequest(
            request_id='req-patrol', user_id='owner', conversation_id=session.conversation_id,
            turn_id='turn-patrol', utterance='집에 별일 없나 한 바퀴 둘러봐',
            robot_state=RobotState(), available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '충전소'),
        ))
        assert res_patrol.provider_result.provider == LOCAL_SLM_OFFLINE_PROVIDER
        assert res_patrol.decision.type == 'tool_call'
        assert res_patrol.decision.tool_name == 'request_patrol'
        assert res_patrol.decision.arguments == {'thoroughness': 'normal'}
        assert res_patrol.safety.allowed is True

        # 3) Internet-dependent query -> local SLM gives polite Korean offline reply.
        res_weather = orch.handle(SpeechAgentRequest(
            request_id='req-weather', user_id='owner', conversation_id=session.conversation_id,
            turn_id='turn-weather', utterance='오늘 서울 날씨 알려줘',
            robot_state=RobotState(), available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '충전소'),
        ))
        assert res_weather.provider_result.provider == LOCAL_SLM_OFFLINE_PROVIDER
        assert res_weather.decision.type == 'message'
        assert '인터넷' in res_weather.decision.message
    finally:
        orch.close()


def test_settings_and_factory_wire_local_slm_cleanly():
    settings = Settings.from_env({
        'MALBUT_AGENT_PROVIDER': 'mock',
        'MALBUT_LOCAL_SLM_ENABLED': 'true',
        'MALBUT_LOCAL_SLM_BASE_URL': 'http://127.0.0.1:8081',
        'MALBUT_LOCAL_SLM_MODEL': 'Qwen3.5-2B-Q4_K_M',
    })
    settings.validate_for_dialogue(require_api_key=False)
    runtime = build_orchestrator(settings, http_server=False)
    try:
        assert runtime.local_slm is not None
        assert runtime.speech_addressee.local_slm is runtime.local_slm
        assert runtime.local_slm_router_enabled is True
        assert runtime.local_slm_offline_enabled is True
        health = runtime.provider_health()
        assert health['local_slm']['state'] == 'closed'
        assert health['local_slm']['model'] == 'Qwen3.5-2B-Q4_K_M'
    finally:
        runtime.close()


def test_router_prompt_omits_examples_for_disabled_tools():
    from malbut_agent_server.local_slm import _build_router_prompt_and_grammar

    system, grammar, label_map = _build_router_prompt_and_grammar(
        frozenset({'cancel_voice_mission'}),
        ('거실', '주방'),
    )
    assert list(label_map) == ['stop']
    assert '"stop"' in grammar and '"follow"' not in grammar and '"nav:거실"' not in grammar
    assert '-> stop' in system
    assert '-> follow' not in system
    assert '-> patrol:' not in system
    assert '-> nav:거실' not in system
    assert '-> reloc:auto' not in system
    assert '-> recovery' not in system
    assert '-> cloud' in system


def test_router_rejects_ungrounded_navigation_location_and_falls_back_to_cloud():
    cloud = _RecordingCloudProvider(reply_text='화장실은 지도에 없어요.')
    # Simulate a local SLM hallucinating a registered room ("주방") for an unregistered room ("화장실").
    local_client = LocalSLMClient(transport=lambda u, p, t: _fake_completion('nav:주방'))
    orch = _make_orchestrator(cloud, local_client)
    try:
        session = orch.conversation_store.resume_or_create('owner')
        req = SpeechAgentRequest(
            request_id='req-ungrounded',
            user_id='owner',
            conversation_id=session.conversation_id,
            turn_id='turn-ungrounded',
            utterance='화장실로 가줘',
            robot_state=RobotState(),
            available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '주방', '안방', '충전소'),
        )
        result = orch.handle(req)
        assert cloud.calls == 1
        assert result.provider_result.provider == 'openai-stub'
        assert result.decision.message == '화장실은 지도에 없어요.'
    finally:
        orch.close()


@pytest.mark.parametrize('utterance,label,expected_loc', [
    ('부엌으로 가줘', 'nav:주방', '주방'),
    ('충전하러 가줘', 'nav:충전소', '충전소'),
])
def test_router_accepts_grounded_navigation_aliases(utterance, label, expected_loc):
    client = LocalSLMClient(transport=lambda u, p, t: _fake_completion(label))
    req = _speech_request(utterance)
    routed = route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS)
    assert routed is not None
    assert routed.decision.tool_name == 'request_navigation'
    assert routed.decision.arguments == {'location': expected_loc}


def test_offline_prompt_omits_disabled_tools_and_rejects_ungrounded_navigation():
    from malbut_agent_server.local_slm import _build_offline_prompt_and_grammar

    system, grammar = _build_offline_prompt_and_grammar(
        {'stop': ('cancel_voice_mission', {})},
        ('거실', '주방'),
    )
    assert '"stop"' in grammar and '"follow"' not in grammar and '"nav:거실"' not in grammar
    assert 'ACTION: stop' in system
    assert 'ACTION: follow' not in system
    assert 'ACTION: nav:거실' not in system
    assert 'ACTION: reply' in system

    client = LocalSLMClient(
        transport=lambda u, p, t: _fake_completion('ACTION: nav:주방\nREPLY: 주방으로 이동할게요.'),
    )
    req = _speech_request('화장실로 가줘')
    assert resolve_offline_local_slm(client, req, SPEECH_MISSION_TOOLS) is None


def test_router_rejects_ambiguous_multi_location_navigation():
    client = LocalSLMClient(transport=lambda u, p, t: _fake_completion('nav:주방'))
    req = _speech_request('거실 주방 다 가줘')
    assert route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS) is None


@pytest.mark.parametrize('utterance', [
    '안녕 제이크',
    '고마워',
    '화장실로 가줘',
    '오늘 저녁 메뉴 뭐가 좋을까?',
    '오늘 기분이 꽤 좋네',
    '이리 와',
])
def test_router_positive_signal_gate_skips_slm_for_non_commands_and_unknown_rooms(utterance):
    called = []

    def must_not_call(*args, **kwargs):
        called.append((args, kwargs))
        return _fake_completion('cloud')

    client = LocalSLMClient(transport=must_not_call)
    req = _speech_request(utterance, locations=('거실', '주방', '안방', '충전소'))
    assert route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS) is None
    assert called == [], f'Positive signal gate should skip SLM for {utterance!r}'


@pytest.mark.parametrize('utterance', [
    '멈춰',
    '정지',
    '그만해',
    '따라오지 마',
])
def test_router_deterministic_urgent_stop_skips_slm_in_zero_ms(utterance):
    called = []

    def must_not_call(*args, **kwargs):
        called.append((args, kwargs))
        return _fake_completion('stop')

    client = LocalSLMClient(transport=must_not_call)
    req = _speech_request(utterance)
    routed = route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS)
    assert called == []
    assert routed is not None
    assert routed.provider == LOCAL_SLM_ROUTER_PROVIDER
    assert routed.model == 'deterministic-stop'
    assert routed.latency_ms == 0.0
    assert routed.decision.tool_name == 'cancel_voice_mission'


def test_local_clock_reply_formats_kst_time_date_weekday_and_tone():
    kst = ZoneInfo('Asia/Seoul')
    snap_polite = SimpleNamespace(pending=None, source={}, context={})
    snap_casual = SimpleNamespace(
        pending=None,
        source={},
        context={'response_settings': {'tone': '친근한 반말'}},
    )
    dt_pm = datetime(2026, 12, 20, 14, 25, tzinfo=kst)
    dt_on_hour = datetime(2026, 12, 20, 9, 0, tzinfo=kst)

    res_time = local_clock_reply(_speech_request('지금 몇 시야?'), snap_polite, now=dt_pm)
    assert res_time is not None
    assert res_time.provider == 'malbut-dialogue'
    assert res_time.model == 'local-clock-v1'
    assert res_time.latency_ms == 0.0
    assert res_time.decision.message == '지금은 오후 2시 25분이에요.'

    res_hour = local_clock_reply(_speech_request('제이크 지금 몇 시야'), snap_casual, now=dt_on_hour)
    assert res_hour is not None
    assert res_hour.decision.message == '지금은 오전 9시야.'

    res_date = local_clock_reply(_speech_request('오늘 며칠이야?'), snap_polite, now=dt_pm)
    assert res_date is not None
    assert res_date.decision.message == '오늘은 12월 20일 일요일이에요.'

    res_day = local_clock_reply(_speech_request('오늘 무슨 요일이야?'), snap_casual, now=dt_pm)
    assert res_day is not None
    assert res_day.decision.message == '오늘은 일요일이야.'

    res_utc = local_clock_reply(
        _speech_request('현재 시간 알려줘'),
        snap_polite,
        now=datetime(2026, 12, 20, 0, 5, tzinfo=timezone.utc),
    )
    assert res_utc is not None
    assert res_utc.decision.message == '지금은 오전 9시 5분이에요.'


@pytest.mark.parametrize('utterance', [
    '뉴욕 지금 몇 시야?',
    '아까 몇 시에 순찰했어?',
    '내일 몇 시에 깨워줘',
    '아침 7시 알람 맞춰줘',
    '전에 우리가 잡았던 전시 약속은 무슨 요일이었지?',
    '어제 며칠이었어?',
])
def test_local_clock_reply_ignores_non_current_or_complex_time_queries(utterance):
    snap = SimpleNamespace(pending=None, source={}, context={})
    assert local_clock_reply(_speech_request(utterance), snap) is None


def test_orchestrator_answers_local_clock_in_zero_ms_even_when_cloud_is_offline():
    cloud = _RecordingCloudProvider(error=ProviderError('network unreachable'))
    local_calls = []

    def must_not_call(*args, **kwargs):
        local_calls.append((args, kwargs))
        return _fake_completion('cloud')

    local_client = LocalSLMClient(transport=must_not_call)
    orch = _make_orchestrator(cloud, local_client)
    try:
        session = orch.conversation_store.resume_or_create('owner')
        req = SpeechAgentRequest(
            request_id='req-clock',
            user_id='owner',
            conversation_id=session.conversation_id,
            turn_id='turn-clock',
            utterance='지금 몇 시야?',
            robot_state=RobotState(),
            available_tools=SPEECH_MISSION_TOOLS,
            navigation_locations=('거실', '주방'),
        )
        result = orch.handle(req)
        assert cloud.calls == 0
        assert local_calls == []
        assert result.provider_result.provider == 'malbut-dialogue'
        assert result.provider_result.model == 'local-clock-v1'
        assert result.decision.type == 'message'
        assert '지금은 ' in result.decision.message
        assert '시' in result.decision.message
    finally:
        orch.close()


def test_router_blocks_manual_control_misroute_on_manual_recovery_utterance():
    client = LocalSLMClient(transport=lambda u, p, t: _fake_completion('manual'))
    req = _speech_request('로봇의 수동 복구 동작을 한 번 실행해 줘.')
    assert route_speech_fast_path(client, req, SPEECH_MISSION_TOOLS) is None


def test_local_greeting_reply_handles_bare_greetings_and_skips_sentences():
    snap_polite = SimpleNamespace(pending=None, source={}, context={})
    snap_casual = SimpleNamespace(
        pending=None,
        source={},
        context={'response_settings': {'tone': '친근한 반말'}},
    )
    res_p = local_greeting_reply(_speech_request('안녕 제이크'), snap_polite)
    assert res_p is not None and res_p.model == 'local-greeting-v1'
    assert res_p.decision.message == '안녕하세요! 무엇을 도와드릴까요?'

    res_c = local_greeting_reply(_speech_request('제이크야 하이!'), snap_casual)
    assert res_c is not None and res_c.decision.message == '안녕! 무엇을 도와줄까?'

    for non_bare in ('안녕 기분 어때?', '안녕, 오늘 날씨 어때?', '방으로 좀 가 줘.'):
        assert local_greeting_reply(_speech_request(non_bare), snap_polite) is None
