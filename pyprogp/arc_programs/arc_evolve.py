def arc_evolve(incumbent, training, confirmation, attempt_limit):
    baseline = need('evaluate', incumbent, training, 'training')
    return draft_policy(incumbent, baseline, training, confirmation, None, attempt_limit)
