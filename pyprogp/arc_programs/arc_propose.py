def arc_propose(incumbent, baseline, training, confirmation, previous, remaining):
    if remaining == 0:
        return incumbent
    proposal = need('propose', incumbent, baseline, previous)
    child = proposal['revision']
    attempts = None if remaining == None else remaining - 1
    if proposal['finished']:
        return incumbent
    if child == None:
        return arc_propose(incumbent, baseline, training, confirmation, proposal, attempts)
    trial = need('evaluate', child, training, 'training')
    passed = better_q(trial, baseline)
    active = need('promote', incumbent, child, confirmation) if passed else incumbent
    if active == incumbent:
        error = 'Fresh confirmation did not reproduce a verified improvement.' if passed else 'The training trial did not show a verified improvement.'
        return arc_propose(incumbent, baseline, training, confirmation, put(proposal, 'error', error), attempts)
    return active
