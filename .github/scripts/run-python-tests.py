#!/usr/bin/env python3
"""One source of truth for Python CI suites."""

import argparse
import os
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
AGENT_TESTS = Path('malbut_agent_server/test')
HOMECAM_TESTS = Path('homecam_agent/test')
# Preserve the existing ROS-backed suite. Some files also contain offline
# cases; running them with ROS exercises a different boundary, not a duplicate.
AGENT_ROS_TESTS = (
    'test_node_communication_ros.py', 'test_ros_memory_communication.py',
    'test_ros_weather_communication.py', 'test_weather_action.py',
    'test_speech_addressee_service_ros.py',
    'test_ros_speech_missions.py', 'test_ros_speech_prefetch.py', 'test_homecam_query.py',
    'test_manager_boundary_ros.py',
    'test_voice_map_actions_ros.py', 'test_voice_lab_graph.py', 'test_speech_scene_ros.py',
    'test_patrol_conversation_ros.py',
)


def test_files(suite, *, root=ROOT):
    """Discover and validate Python test files for a CI suite."""
    agent = {path.relative_to(root) for pattern in ('test_*.py', '*_test.py')
             for path in (root / AGENT_TESTS).rglob(pattern)}
    homecam = {path.relative_to(root) for pattern in ('test_*.py', '*_test.py')
               for path in (root / HOMECAM_TESTS).rglob(pattern)}
    if suite == 'agent':
        selected = agent
    elif suite == 'homecam':
        selected = homecam
    elif suite == 'agent-ros':
        selected = {AGENT_TESTS / name for name in AGENT_ROS_TESTS}
    else:
        raise ValueError(f'Unknown suite: {suite}')
    if not selected:
        raise ValueError(f'Empty test suite: {suite}')
    missing = [str(path) for path in sorted(selected) if not (root / path).is_file()]
    if missing:
        raise ValueError('Missing CI tests: ' + ', '.join(missing))
    if suite == 'agent-ros':
        return [AGENT_TESTS / name for name in AGENT_ROS_TESTS]
    return sorted(selected, key=str)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('suite', choices=('agent', 'homecam', 'agent-ros'))
    parser.add_argument('--list', action='store_true', help='List files without running pytest')
    parser.add_argument('--junitxml', help='Write a pytest JUnit report')
    args = parser.parse_args(argv)
    try:
        paths = test_files(args.suite)
    except ValueError as error:
        parser.error(str(error))
    if args.list:
        print('\n'.join(map(str, paths)))
        return 0
    env = os.environ.copy()
    # Navigation fixtures import Bringup's User Map, which uses AutoSLAM's map_view.
    roots = [str(ROOT / 'malbut_agent_server'),
             str(ROOT / 'malbut_autoslam')]
    if env.get('PYTHONPATH'):
        roots.append(env['PYTHONPATH'])
    env['PYTHONPATH'] = os.pathsep.join(roots)
    command = [sys.executable, '-m', 'pytest', '-q', '-rs']
    if args.junitxml:
        command.append('--junitxml=' + args.junitxml)
    print(f'CI Python suite: {args.suite} ({len(paths)} files)', flush=True)
    # Agent tests historically run from their package root; retain relative
    # fixture paths and subprocess behavior rather than changing test semantics.
    cwd = ROOT / AGENT_TESTS.parent if args.suite in ('agent', 'agent-ros') else ROOT
    targets = [str(ROOT / path) for path in paths]
    return subprocess.call(command + targets, cwd=cwd, env=env)


if __name__ == '__main__':
    sys.exit(main())
