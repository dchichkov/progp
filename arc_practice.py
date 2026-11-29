'''Bounded, observation-only exploration of public ARC-AGI-3 demos.'''

import argparse
from collections import Counter, defaultdict, deque
from contextlib import redirect_stdout
from hashlib import sha256
import json
from importlib.metadata import version
from pathlib import Path
import sys
import sysconfig


GAMES = ('ar25', 'bp35', 'ft09', 'ls20', 'vc33')
SDK_VERSION = '0.9.10'
DEFAULT_CACHE = Path(sysconfig.get_path('purelib')) / 'arc_practice_environments'


def grid(frame):
    # The SDK exposes a sequence of visible grids; the last is the current view.
    return tuple(tuple(map(int, row)) for row in frame.frame[-1])


def evidence(pixels):
    return {
        'size': [len(pixels[0]), len(pixels)],
        'colors': dict(sorted(Counter(c for row in pixels for c in row).items())),
        'digest': sha256(repr(pixels).encode()).hexdigest()[:16],
    }


def targets(pixels):
    '''Try a real cell near each component centroid, then cover the full grid.'''
    width, height = len(pixels[0]), len(pixels)
    counts = Counter(c for row in pixels for c in row)
    seen = set()
    ranked = []
    for y in range(height):
        for x in range(width):
            if (x, y) in seen:
                continue
            color = pixels[y][x]
            queue = deque([(x, y)])
            seen.add((x, y))
            cells = []
            while queue:
                a, b = queue.popleft()
                cells.append((a, b))
                for u, v in ((a-1, b), (a+1, b), (a, b-1), (a, b+1)):
                    if (0 <= u < width and 0 <= v < height
                            and (u, v) not in seen and pixels[v][u] == color):
                        seen.add((u, v))
                        queue.append((u, v))
            n = len(cells)
            sx, sy = (sum(axis) for axis in zip(*cells))
            point = min(cells, key=lambda p: ((n*p[0]-sx)**2 + (n*p[1]-sy)**2, p))
            ranked.append((counts[color], -n, point))
    centers = [point for _, _, point in sorted(ranked)]
    used = set(centers)
    return centers + [(x, y) for y in range(height) for x in range(width)
                      if (x, y) not in used]


class Explorer:
    def __init__(self):
        self.tried = defaultdict(Counter)
        self.choices = {}

    def choose(self, frame, pixels):
        ids = tuple(sorted(set(map(int, frame.available_actions))))
        key = frame.levels_completed, ids, pixels
        if key not in self.choices:
            choices = [(a, None) for a in ids if a != 6]
            if 6 in ids:
                choices.extend((6, xy) for xy in targets(pixels))
            self.choices[key] = choices
        tried = self.tried[key]
        action = min(self.choices[key], key=tried.__getitem__)
        tried[action] += 1
        action_id, xy = action
        return action_id, {} if xy is None else dict(zip(('x', 'y'), xy))


def outcome(frame, steps):
    return dict(game_id=frame.game_id, levels_completed=frame.levels_completed,
                win_levels=frame.win_levels, state=frame.state.name, step_count=steps)


def step(env, frame, action_type, action_id, data):
    if action_id not in frame.available_actions:
        raise ValueError(f'action {action_id} is not advertised by {frame.game_id}')
    return env.step(action_type.from_id(action_id), data=data)


def explore(env, action_type, limit):
    frame = env.reset()
    events = [{'kind': 'reset'}]
    pixels = grid(frame)
    observations = [dict(event=0, **evidence(pixels))]
    explorer = Explorer()
    changed = steps = 0
    while steps < limit and frame.state.name == 'NOT_FINISHED' and frame.available_actions:
        action_id, data = explorer.choose(frame, pixels)
        next_frame = step(env, frame, action_type, action_id, data)
        events.append(dict(kind='step', action_id=action_id, data=data))
        steps += 1
        next_pixels = grid(next_frame)
        changed += next_pixels != pixels
        if next_frame.levels_completed != frame.levels_completed:
            observations.append(dict(event=steps, levels_completed=next_frame.levels_completed,
                                     **evidence(next_pixels)))
        frame, pixels = next_frame, next_pixels
    if observations[-1]['event'] != steps:
        observations.append(dict(event=steps, **evidence(pixels)))
    reason = ('terminal' if frame.state.name != 'NOT_FINISHED' else
              'step budget exhausted' if steps == limit else 'no advertised actions')
    return dict(**outcome(frame, steps), events=events, visible_changes=changed,
                observations=observations, stop_reason=reason)


def replay(env, action_type, expected):
    frame = None
    steps = 0
    events = expected['events']
    if not events or events[0]['kind'] != 'reset':
        raise ValueError('a replay must start with a reset')
    for event in events:
        if event['kind'] == 'reset':
            frame = env.reset()
        elif event['kind'] == 'step':
            frame = step(env, frame, action_type, event['action_id'], event['data'])
            steps += 1
        else:
            raise ValueError(f'unknown replay event: {event!r}')
    actual = outcome(frame, steps)
    for key, value in actual.items():
        if value != expected[key]:
            raise ValueError(f'{frame.game_id}: {key}: replay got {value!r}, log reports {expected[key]!r}')
    return dict(**actual, events=events)


def run(args):
    from arc_agi import Arcade, OperationMode
    from arcengine import GameAction

    installed = version('arc-agi')
    if installed != SDK_VERSION:
        raise ValueError(f'expected arc-agi=={SDK_VERSION}, found {installed}')
    if not args.environments_dir.is_dir():
        raise ValueError(f'official offline cache directory not found: {args.environments_dir}')
    recorded = json.loads(args.replay.read_text())['games'] if args.replay else None
    selected = (tuple(g for g in GAMES if recorded is None or g in recorded)
                if args.game == 'all' else (args.game,))
    if not selected:
        raise ValueError('no public practice games selected')
    reports = {}
    for game_id in selected:
        arcade = Arcade(operation_mode=OperationMode.OFFLINE,
                        environments_dir=str(args.environments_dir))
        env = arcade.make(game_id)
        if env is None:
            raise ValueError(f'could not load {game_id} from {args.environments_dir}')
        reports[game_id] = (explore(env, GameAction, args.max_steps) if recorded is None
                            else replay(env, GameAction, recorded[game_id]))
    return dict(arc_agi_version=installed, games=reports)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--game', choices=('all', *GAMES), default='all')
    parser.add_argument('--max-steps', type=int, default=32, help='positive step cap per game (exploration only)')
    parser.add_argument('--environments-dir', type=Path, default=DEFAULT_CACHE, help='official offline environment cache')
    parser.add_argument('--replay', type=Path, help='replay a previously emitted JSON report')
    args = parser.parse_args()
    if args.max_steps < 1:
        parser.error('--max-steps must be positive')
    try:
        with redirect_stdout(sys.stderr):
            result = run(args)
    except (OSError, ValueError, KeyError, ImportError) as exc:
        print(f'arc_practice: {exc}', file=sys.stderr)
        return 2
    print(json.dumps(result, sort_keys=True))
    return int(any(report['state'] != 'WIN' for report in result['games'].values()))


if __name__ == '__main__':
    sys.exit(main())
