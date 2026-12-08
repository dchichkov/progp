"""The public ARC-AGI-3 SDK boundary for checked Articoder programs."""

from hashlib import sha256
from importlib.metadata import version
from pathlib import Path
import sysconfig


VERSIONS = {
    "ar25": "ar25-0c556536",
    "bp35": "bp35-0a0ad940",
    "dc22": "dc22-fdcac232",
    "ft09": "ft09-0d8bbf25",
    "ls20": "ls20-9607627b",
    "tr87": "tr87-cd924810",
    "vc33": "vc33-5430563c",
}
DEFAULT_CACHE = Path(sysconfig.get_path("purelib")) / "arc_practice_environments"
SDK_VERSION = "0.9.10"


def observation(state, levels, total, actions, grids):
    grid = grids[-1] if grids else []
    return {
        "state": state, "levels": levels, "total": total,
        "actions": sorted(set(actions)), "grid": grid, "frames": grids,
        "width": len(grid[0]) if grid else 64, "height": len(grid) if grid else 64,
    }


class SDKSession:
    def __init__(self, env, expected, action_type):
        self.env = env
        self.game_id = expected
        self.action_type = action_type

    def view(self, frame):
        if frame is None or frame.game_id != self.game_id:
            raise ValueError(f"Missing observation from {self.game_id}")
        grids = [layer.tolist() for layer in frame.frame]
        return observation(
            frame.state.name, frame.levels_completed, frame.win_levels,
            frame.available_actions, grids,
        )

    def reset(self):
        return self.view(self.env.reset())

    def step(self, move):
        action = self.action_type.from_id(move[0])
        data = {"x": move[1], "y": move[2]} if len(move) == 3 else {}
        return self.view(self.env.step(action, data=data))


class SDKWorlds:
    @staticmethod
    def frame_bytes(frame):
        from pydantic_core import to_json

        return to_json(frame)

    @staticmethod
    def frame_fingerprint(frame):
        # SDKSession.view produces one map of integers, pixel arrays and an ASCII
        # enum name. Sorting its keys gives the same compact JSON as older receipts.
        return sha256(SDKWorlds.frame_bytes(dict(sorted(frame.items())))).hexdigest()

    def __init__(self, cache):
        from arc_agi import Arcade, OperationMode
        from arcengine import GameAction

        if version("arc-agi") != SDK_VERSION:
            raise ValueError(f"Install arc-agi=={SDK_VERSION}")
        if not cache.is_dir():
            raise ValueError(f"Official offline cache is missing: {cache}")
        self.arcade = Arcade(environments_dir=str(cache), operation_mode=OperationMode.OFFLINE)
        self.action_type = GameAction

    def __call__(self, task):
        game, seed = task
        expected = VERSIONS[game]
        env = self.arcade.make(expected, seed=seed)
        if env is None:
            raise ValueError(f"Official offline environment is missing: {expected}")
        return SDKSession(env, expected, self.action_type)
