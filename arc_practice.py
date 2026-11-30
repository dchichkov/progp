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


class VC33Search:
    """Branch on visible configurations, replaying a prefix only when needed."""

    def __init__(self):
        self.nodes = {}
        self.level = 0

    @staticmethod
    def key(frame, pixels):
        # The first row is the budget meter, not part of the puzzle board.
        return frame.levels_completed, pixels[1:], tuple(frame.available_actions)

    @staticmethod
    def probes(pixels):
        width = len(pixels[0])
        points = []
        bands = []
        for y, row in enumerate(pixels[1:], 1):
            xs = [x for x, color in enumerate(row) if color == 14]
            if xs:
                if not bands or bands[-1][-1][0] != y - 1:
                    bands.append([])
                bands[-1].append((y, xs))
        markers = [(sum(xs) / len(xs), y)
                   for band in bands for y, xs in [band[len(band) // 2]]]
        gap = abs(markers[0][0] - markers[1][0]) if len(markers) == 2 else 0

        if pixels[45][1] == 9:
            points.append((0, (1, 45)))
        for y, row in enumerate(pixels[1:], 1):
            for x, color in enumerate(row):
                if color != 9 or (x and row[x - 1] == 9) or pixels[y - 1][x] == 9:
                    continue
                right, bottom = x, y
                while right + 1 < width and row[right + 1] == 9:
                    right += 1
                while bottom + 1 < len(pixels) and pixels[bottom + 1][x] == 9:
                    bottom += 1
                points.append((1, ((x + right) // 2, (y + bottom) // 2)))
        for x, y in reversed(markers):
            points.extend((0 if gap == 0 else 2, (u, y))
                          for u in range(max(0, int(x) - 1), min(width, int(x) + 5)))
        points.extend((3 if pixels[y][x] == 5 else 4, (x, y))
                      for x, y in targets(pixels)[:48] if y)
        seen = set()
        probes = []
        for priority, xy in points:
            if xy not in seen:
                seen.add(xy)
                probes.append((priority, xy))
        return gap, deque(sorted(probes, key=lambda probe: probe[0]))

    def run(self, current, advance, restart, remaining):
        frame, pixels = current()
        prefix = ()
        age = 0
        while remaining() and frame.state.name == 'NOT_FINISHED':
            if frame.levels_completed >= 2 or 6 not in frame.available_actions:
                return
            key = self.key(frame, pixels)
            if frame.levels_completed > self.level:
                self.level = frame.levels_completed
                self.nodes.clear()
            if key not in self.nodes and len(prefix) < 24:
                gap, probes = self.probes(pixels)
                self.nodes[key] = prefix, gap, probes
            options = [(k, path, gap, probes) for k, (path, gap, probes) in self.nodes.items()
                       if probes and (k == key and age < 24 or len(path) < remaining())]
            if not options:
                return
            target, path, _, probes = min(options, key=lambda node: (
                node[3][0][0] + min(node[2], 32) / 16,
                node[0] != key, len(node[1])))
            if target != key or age >= 24:
                restart()
                for xy in path:
                    frame, _ = current()
                    if frame.state.name != 'NOT_FINISHED' or 6 not in frame.available_actions:
                        return
                    advance(6, dict(zip(('x', 'y'), xy)))
                frame, pixels = current()
                if frame.state.name != 'NOT_FINISHED' or self.key(frame, pixels) != target:
                    return
                prefix, age = path, len(path)
            _, xy = probes.popleft()
            advance(6, dict(zip(('x', 'y'), xy)))
            age += 1
            frame, pixels = current()
            if self.key(frame, pixels) != target:
                prefix = (*prefix, xy)


def search_vc33_third(current, advance, remaining):
    """Use the visible paired gates to bring the floating bars to their marks."""
    _, pixels = current()
    gates = []
    for y, row in enumerate(pixels[1:], 1):
        for x in range(len(row) - 6):
            band = row[x:x + 6]
            if band == (9, 9, 5, 5, 9, 9) and pixels[y - 1][x:x + 6] != band:
                gates.append(((x, y), (x + 4, y)))
    gates.sort()
    if len(gates) != 4:
        return

    def runs(board, color, length):
        for y, row in enumerate(board[1:], 1):
            for x in range(len(row) - length + 1):
                if (row[x:x + length] == (color,) * length
                        and (x == 0 or row[x - 1] != color)
                        and (x + length == len(row) or row[x + length] != color)):
                    yield x, y

    bars = []
    for color in (14, 15, 11):
        floats = list(runs(pixels, color, 3))
        marks = list(runs(pixels, color, 2))
        if len(floats) != 1 or len(marks) != 1:
            return
        x, y = floats[0]
        bars.append((x, color, y, marks[0][1]))
    bars.sort()

    # Each left button draws from the chamber to its right; the paired
    # button sends water back. Work downstream first, so a full intermediate
    # chamber gets space before we try to feed it again.
    tried = defaultdict(set)
    while remaining():
        frame, pixels = current()
        if frame.levels_completed != 2 or frame.state.name != 'NOT_FINISHED' or 6 not in frame.available_actions:
            return
        if pixels[0].count(7) <= 2:
            return
        heights = []
        for x, color, initial, goal in bars:
            rows = [y for px, y in runs(pixels, color, 3) if px == x]
            if rows:
                heights.append(rows[0] - goal)
            else:
                # The bar can be obscured when drained. Its water surface
                # still gives a direction in which to move it.
                surface = next((y for y, row in enumerate(pixels[1:], 1)
                                if row[x] == 0), gates[0][0][1] + 2)
                heights.append(surface - 1 - goal)
        left, middle, right = heights
        choices = []
        if left > 0:
            choices.extend((gates[0][0], gates[1][0], gates[2][0]))
        elif left < 0:
            choices.append(gates[0][1])
        if right < 0 or (middle > 0 and right <= 0):
            choices.append(gates[3][0])
        if right > 0:
            if middle > 0:
                choices.append(gates[2][1])
            choices.append(gates[3][1])
        if middle < 0:
            choices.append(gates[2][0])
        elif middle > 0:
            choices.append(gates[2][1])
        if not any(heights):
            choices.extend((x + 1, goal) for x, _, _, goal in bars)
        board = pixels[1:]
        point = next((point for point in choices if point not in tried[board]), None)
        if point is None:
            return
        tried[board].add(point)
        x, y = point
        advance(6, {'x': x, 'y': y})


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
    def advance(action_id, data):
        nonlocal frame, pixels, changed, steps
        next_frame = step(env, frame, action_type, action_id, data)
        events.append(dict(kind='step', action_id=action_id, data=data))
        steps += 1
        next_pixels = grid(next_frame)
        changed += next_pixels != pixels
        if next_frame.levels_completed != frame.levels_completed:
            observations.append(dict(event=len(events) - 1, levels_completed=next_frame.levels_completed,
                                     **evidence(next_pixels)))
        frame, pixels = next_frame, next_pixels
    def restart():
        nonlocal frame, pixels
        frame = env.reset()
        pixels = grid(frame)
        events.append({'kind': 'reset'})
        observations.append(dict(event=len(events) - 1, **evidence(pixels)))

    if frame.game_id.startswith('ar25-') and len(pixels) == len(pixels[0]) == 64:
        def silhouette(color, columns):
            return [(x, y) for y in range(63) for x in columns if pixels[y][x] == color]

        # The gray piece moves opposite its horizontal reflection on the
        # right. Align that reflection with the blue goal, not just its row.
        goal = silhouette(11, range(33, 63))
        if goal:
            goal_x = 62 - max(x for x, _ in goal)
            goal_y = min(y for _, y in goal)
            seen = set()
            while steps < limit and frame.state.name == 'NOT_FINISHED' and frame.levels_completed == 0:
                piece = silhouette(5, range(30))
                if not piece:
                    break
                x = min(x for x, _ in piece)
                y = min(y for _, y in piece)
                if (x, y) in seen or (x, y) == (goal_x, goal_y):
                    break
                seen.add((x, y))
                action = (3 if x > goal_x else 4) if x != goal_x else (2 if y < goal_y else 1)
                if action not in frame.available_actions:
                    break
                advance(action, {})
            seen = set()
            while (steps < limit and frame.state.name == 'NOT_FINISHED'
                   and frame.levels_completed == 1):
                divider = [x for x, color in enumerate(pixels[0]) if color == 10]
                if len(divider) != 3:
                    break
                columns = range(divider[0])
                piece = silhouette(4, columns)
                target = silhouette(11, columns)
                if not piece or not target:
                    break
                x, y = min(px for px, _ in piece), min(py for _, py in piece)
                tx, ty = min(px for px, _ in target), min(py for _, py in target)
                # Moving the divider shifts the left piece by twice its displacement.
                # The dark divider marker indicates divider control; action 5
                # transfers control to the piece and moves the marker off the divider.
                divider_active = any(row[divider[1]] == 0 for row in pixels[:63])
                key = (tuple(divider), x, y, divider_active)
                if key in seen:
                    break
                seen.add(key)
                if divider_active:
                    action = 3 if x > tx else 4 if x < tx else 5
                elif y != ty:
                    action = 2 if y < ty else 1
                else:
                    break
                if action not in frame.available_actions:
                    break
                advance(action, {})
            if frame.levels_completed == 2 and frame.state.name == 'NOT_FINISHED':
                def tiles(color):
                    return {(x, y) for y in range(21) for x in range(21)
                            if pixels[3*y][3*x] == color}

                def bounds_origin(cells):
                    return min(x for x, _ in cells), min(y for _, y in cells)

                def live_third():
                    return (steps < limit and frame.levels_completed == 2
                            and frame.state.name == 'NOT_FINISHED')

                def move_third(action):
                    if not live_third() or action not in frame.available_actions:
                        return False
                    advance(action, {})
                    return True

                blue, gray = tiles(11), tiles(5)
                pieces = [{(x, y) for x, y in gray if (x < 10) == left}
                          for left in (True, False)]
                if blue and all(pieces):
                    # The two blue layouts mirror each other vertically.
                    # The gray silhouettes fit the lower layout in their
                    # original orientation; the upper one is their reflection.
                    axis = (min(y for _, y in blue) + max(y for _, y in blue)) // 2
                    lower = {(x, y) for x, y in blue if y > axis}
                    while live_third():
                        rail = tiles(10)
                        if not rail:
                            break
                        row = max(range(21), key=lambda y: sum(ry == y for _, ry in rail))
                        if row == axis:
                            break
                        if not move_third(1 if row > axis else 2) or tiles(10) == rail:
                            break

                    for index, piece in enumerate(pieces):
                        ox, oy = bounds_origin(piece)
                        shape = {(x - ox, y - oy) for x, y in piece}

                        def body(x, y):
                            return {(x + dx, y + dy) for dx, dy in shape}

                        def fit(x, y):
                            return len(body(x, y) & lower)

                        # Retain the original silhouette even if an aligned
                        # piece no longer draws a selection marker.
                        tx, ty = max(((x, y) for y in range(axis + 1, 21) for x in range(21)),
                                     key=lambda p: (fit(*p), -abs(p[0] - ox) - abs(p[1] - oy)))
                        if not move_third(5):
                            break
                        x, y = ox, oy
                        seen = set()
                        while live_third():
                            gray = tiles(5)
                            matches = [(px, py) for py in range(21) for px in range(21)
                                       if body(px, py) <= gray]
                            if not matches:
                                break
                            x, y = min(matches, key=lambda p: abs(p[0] - x) + abs(p[1] - y))
                            if (x, y) in seen or (x, y) == (tx, ty):
                                break
                            seen.add((x, y))
                            # Move the left piece below the rail before crossing;
                            # move the right piece across before descending.
                            horizontal = 3 if x > tx else 4 if x < tx else None
                            vertical = 1 if y > ty else 2 if y < ty else None
                            for action in ((vertical, horizontal) if index == 0 else (horizontal, vertical)):
                                if action is not None and move_third(action):
                                    if not live_third() or tiles(5) != gray:
                                        break
                            else:
                                break
            if frame.levels_completed == 3 and frame.state.name == 'NOT_FINISHED':
                def fourth_tiles(color):
                    # Sample tile edges: the selection dots are in the centers.
                    return {(x, y) for y in range(21) for x in range(21)
                            if pixels[3*y][3*x] == color}

                def move_fourth(action):
                    if (steps >= limit or frame.levels_completed != 3
                            or frame.state.name != 'NOT_FINISHED'
                            or action not in frame.available_actions):
                        return False
                    advance(action, {})
                    return True

                # Separate the two movable gray bodies; the colored guide
                # and divider are not part of either selection.
                pending = fourth_tiles(5)
                bodies = []
                while pending:
                    body = {pending.pop()}
                    frontier = list(body)
                    while frontier:
                        x, y = frontier.pop()
                        for cell in ((x-1, y), (x+1, y), (x, y-1), (x, y+1)):
                            if cell in pending:
                                pending.remove(cell)
                                body.add(cell)
                                frontier.append(cell)
                    bodies.append(body)

                if len(bodies) == 2:
                    # The broad body identifies the horizontal registration
                    # of the pair. Match its outline to the blue guide while
                    # allowing a different row: the divider supplies the
                    # reflection, so guide rows aren't movement commands.
                    wide = max(bodies, key=lambda body: len({x for x, _ in body}))
                    guide = fourth_tiles(11)
                    ax, ay = min(wide)
                    offsets = {gx - ax for gx, gy in guide
                               if {(x + gx - ax, y + gy - ay) for x, y in wide} <= guide}
                    if len(offsets) == 1:
                        shift = offsets.pop()
                        # Moving the divider changes the reflected copies, not
                        # the gray originals. Center it between the blue halves.
                        guide_rows = [y for _, y in guide]
                        axis = (min(guide_rows) + max(guide_rows)) // 2
                        rail = fourth_tiles(10)
                        while rail:
                            row = max(range(21), key=lambda y: sum(ry == y for _, ry in rail))
                            if row == axis or not move_fourth(1 if row > axis else 2):
                                break
                            updated = fourth_tiles(10)
                            if updated == rail:
                                break
                            rail = updated
                        remaining_bodies = list(bodies)
                        for _ in bodies:
                            if not move_fourth(5):
                                break
                            origin = None
                            seen = set()
                            while frame.levels_completed == 3:
                                # The selected body's black center dots tell
                                # us which body action 5 handed control to.
                                marked = {(x, y) for x, y in fourth_tiles(5)
                                          if pixels[3*y+1][3*x+1] == 0}
                                if not marked:
                                    break
                                x = min(px for px, _ in marked)
                                if origin is None:
                                    selected = next((body for body in remaining_bodies
                                                     if marked <= body), None)
                                    if selected is None:
                                        break
                                    remaining_bodies.remove(selected)
                                    origin = x
                                target = origin + shift
                                if x == target or x in seen:
                                    break
                                seen.add(x)
                                if not move_fourth(4 if x < target else 3):
                                    break
            if frame.levels_completed == 4 and frame.state.name == 'NOT_FINISHED':
                def fifth_view():
                    # Exclude the status bars and sample tile corners, not dots.
                    cells = [(x, y, pixels[3*y][3*x]) for y in range(21) for x in range(21)]
                    rail, body, guide = ({(x, y) for x, y, c in cells if c == color}
                                         for color in (10, 5, 11))
                    column = max(range(21), key=lambda x: sum(px == x for px, _ in rail))
                    row = max(range(21), key=lambda y: sum(py == y for _, py in rail))
                    marks = [any(pixels[3*y+1][3*x+1] == 0 for x, y in group)
                             for group in ({(x, y) for x, y in rail if y == row and x != column},
                                           {(x, y) for x, y in rail if x == column and y != row},
                                           body)]
                    selected = marks.index(True) if sum(marks) == 1 else None
                    return (row, column), body, guide, selected

                rails, body, guide, _ = fifth_view()
                if body and guide:
                    ox, oy = min(x for x, _ in body), min(y for _, y in body)
                    shape = {(x - ox, y - oy) for x, y in body}
                    width, height = max(x for x, _ in shape), max(y for _, y in shape)
                    opposite = {(width - x, height - y) for x, y in shape}

                    def registrations(outline):
                        return [(x, y) for y in range(21 - height) for x in range(21 - width)
                                if all((x + dx, y + dy) in guide for dx, dy in outline)]

                    # The fixed guide contains the original outline and its
                    # double reflection; the midpoints register the two rails.
                    goals = {( (y + ry + height) // 2, (x + rx + width) // 2, x, y)
                             for x, y in registrations(shape)
                             for rx, ry in registrations(opposite)
                             if (x + rx + width) % 2 == (y + ry + height) % 2 == 0}
                    if goals:
                        ty_rail, tx_rail, tx, ty = min(
                            goals, key=lambda g: (abs(g[0] - rails[0]) + abs(g[1] - rails[1])
                                                  + abs(g[2] - ox) + abs(g[3] - oy), g))
                        seen = set()
                        while (steps < limit and frame.levels_completed == 4
                               and frame.state.name == 'NOT_FINISHED'):
                            rails, body, _, selected = fifth_view()
                            if not body:
                                break
                            x, y = min(x for x, _ in body), min(y for _, y in body)
                            key = rails, frozenset(body), selected
                            if key in seen:
                                break
                            seen.add(key)
                            row, column = rails
                            if row != ty_rail:
                                control, direction = 0, 1 if row > ty_rail else 2
                            elif column != tx_rail:
                                control, direction = 1, 3 if column > tx_rail else 4
                            elif x != tx:
                                control, direction = 2, 3 if x > tx else 4
                            elif y != ty:
                                control, direction = 2, 1 if y > ty else 2
                            else:
                                break
                            action = direction if selected == control else 5
                            if action not in frame.available_actions:
                                break
                            advance(action, {})
                            if frame.levels_completed != 4 or frame.state.name != 'NOT_FINISHED':
                                break
                            next_rails, next_body, _, next_selected = fifth_view()
                            # Verify each action against its own frame diff:
                            # selection changes dots, not either outline.
                            if action == 5:
                                if next_selected == selected or next_rails != rails or next_body != body:
                                    break
                            elif control == 2:
                                if next_rails != rails or next_body == body:
                                    break
                            elif next_rails == rails or next_body != body:
                                break
            if frame.levels_completed >= 1:
                if observations[-1]['event'] != len(events) - 1:
                    observations.append(dict(event=len(events) - 1, **evidence(pixels)))
                reason = ('terminal' if frame.state.name != 'NOT_FINISHED' else
                          'fourth level cleared' if frame.levels_completed >= 4 else
                          'step budget exhausted' if steps == limit else
                          'fourth-level alignment stopped' if frame.levels_completed == 3 else
                          'third-level alignment stopped' if frame.levels_completed == 2 else
                          'second-level alignment stopped')
                return dict(**outcome(frame, steps), events=events, visible_changes=changed,
                            observations=observations, stop_reason=reason)

    if frame.game_id.startswith('vc33-') and len(pixels) == len(pixels[0]) == 64:
        current = lambda: (frame, pixels)
        remaining = lambda: limit - steps
        VC33Search().run(current, advance, restart, remaining)
        if frame.levels_completed == 2:
            search_vc33_third(current, advance, remaining)
            return dict(**outcome(frame, steps), events=events, visible_changes=changed,
                        observations=observations if observations[-1]['event'] == len(events) - 1 else
                        [*observations, dict(event=len(events) - 1, **evidence(pixels))],
                        stop_reason=('terminal' if frame.state.name != 'NOT_FINISHED' else
                                     'step budget exhausted' if steps == limit else
                                     'third level cleared' if frame.levels_completed >= 3 else
                                     'third-level search stopped'))
    while steps < limit and frame.state.name == 'NOT_FINISHED' and frame.available_actions:
        advance(*explorer.choose(frame, pixels))
    if observations[-1]['event'] != len(events) - 1:
        observations.append(dict(event=len(events) - 1, **evidence(pixels)))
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
