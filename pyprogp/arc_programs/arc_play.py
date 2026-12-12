def arc_play(policy, view, memory, remaining):
    if remaining > 0:
        if view['state'] == 'NOT_FINISHED':
            if len(view['actions']) > 0:
                decision = policy(view, memory)
                if decision == None:
                    return view
                next = need('step', decision, fuel_left())
                return arc_play(policy, next, decision[1], remaining - 1)
            return view
        return view
    return view
