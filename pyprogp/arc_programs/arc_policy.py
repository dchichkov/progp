def arc_policy(view, memory):
    turn = lookup(memory, 'turn', 0)
    actions = view['actions']
    action = actions[turn % len(actions)]
    width = view['width']
    height = view['height']
    index = (31 + turn * 103) % (width * height)
    move = [6, index % width, index // width] if action == 6 else [action]
    return [move, put(memory, 'turn', turn + 1)]
