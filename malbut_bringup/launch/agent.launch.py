"""agent: the speech dialogue Agent, on whenever speech is on."""

# Bringup includes this after the speech module, so "auto" reads whether speech
# actually started (STT and TTS).

from pathlib import Path
import shlex

from launch import LaunchDescription
from launch.actions import DeclareLaunchArgument
from launch.substitutions import LaunchConfiguration
from launch_ros.actions import Node

from malbut_bringup.launch_support import declarations, file_path, module_actions

ARGUMENTS = [
    'speech_python_executable', 'speech_agent_provider', 'speech_agent_user_id',
    'speech_agent_conversation_db', 'speech_manager_commands', 'speech_prerecorded_audio',
    'rgb_topic', 'robot_frame', 'speech_scene_images_enabled',
]
PARTS = {'agent_speech': 'speech'}


def _setup(context):
    def value(name):
        return LaunchConfiguration(name).perform(context)

    modules = getattr(context.locals, 'malbut_modules', None) or {}
    enabled = {}
    for option, module in PARTS.items():
        choice = value(option)
        enabled[option] = (modules.get(module) == '' if choice == 'auto'
                           else choice == 'true')
    if not enabled['agent_speech']:
        raise RuntimeError('Agent has nothing to run: speech did not start')
    for name in ('speech_agent_user_id', 'speech_agent_conversation_db'):
        if not value(name).strip():
            raise RuntimeError(f'{name} must be explicitly configured')
    # Check the file, but keep the venv's own path: resolving its symlink
    # would run system Python without the speech packages.
    python = str(Path(value('speech_python_executable')).expanduser())
    file_path(python, 'speech Python')
    prefix = shlex.quote(python)
    arguments = [
        '--provider', value('speech_agent_provider'),
        '--user-id', value('speech_agent_user_id'),
        '--conversation-db', value('speech_agent_conversation_db'),
        '--prerecorded-audio' if value('speech_prerecorded_audio') == 'true'
        else '--no-prerecorded-audio',
    ]
    if value('speech_manager_commands') == 'true':
        arguments.append('--enable-manager-commands')
    agent_config = Path.home() / '.config/malbut/agent.yaml'
    agent_overrides = [str(agent_config)] if agent_config.is_file() else []
    return [Node(
        package='malbut_agent_server', executable='agent_communication',
        prefix=prefix, output='screen', arguments=arguments,
        parameters=[{'scene_rgb_topic': value('rgb_topic'),
                     'scene_robot_frame': value('robot_frame'),
                     'scene_images_enabled': value('speech_scene_images_enabled') == 'true'},
                    *agent_overrides],
        respawn=True, respawn_delay=5.0,
    )]


def generate_launch_description():
    return LaunchDescription([
        *declarations(ARGUMENTS),
        *[DeclareLaunchArgument(name, default_value='auto', choices=['auto', 'true', 'false'])
          for name in PARTS],
        module_actions('agent', _setup),
    ])
