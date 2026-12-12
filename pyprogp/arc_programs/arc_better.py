def arc_better(candidate, incumbent):
    if len(candidate) == len(incumbent):
        pairs = zip(candidate, incumbent)
        def progress(trial):
            quality = trial['quality']
            return [quality[0], quality[1]]
        def safe(pair):
            new = pair[0]
            old = pair[1]
            if new['task'] == old['task']:
                if new['verified']:
                    new_progress = progress(new)
                    old_progress = progress(old)
                    return all([new_progress[0] >= old_progress[0], new_progress[1] >= old_progress[1]])
                return False
            return False
        def progress_gain(pair):
            return progress(pair[0]) > progress(pair[1])
        def efficiency_change(pair):
            new = pair[0]
            old = pair[1]
            a = new['quality']
            b = old['quality']
            if a == b:
                new_cost = lookup(new, 'instructions_to_progress', None)
                old_cost = lookup(old, 'instructions_to_progress', None)
                if all([new_cost != None, old_cost != None]):
                    return old_cost - new_cost
                return 0
            if a > b:
                return 1
            return -1
        if all(map(safe, pairs)):
            if any(map(progress_gain, pairs)):
                return True
            changes = map(efficiency_change, pairs)
            if all(lambda change: change >= 0, changes):
                return any(lambda change: change > 0, changes)
            return False
        return False
    return False
