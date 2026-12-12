def arc_policy(view, memory):
    g = view['grid']
    w = view['width']
    h = view['height']
    lev = view['levels']
    fresh = lev != lookup(memory, 'level', -1)
    t = 0 if fresh else lookup(memory, 'turn', 0)
    acts = view['actions']
    click = contains(acts, 6)
    simple = map(lambda a: [a], filter(lambda a: a != 6, acts))
    clickonly = not simple if click else False
    axis = [[1], [2], [3], [4]]
    axes = all(lambda a: contains(acts, a), [1, 2, 3, 4])
    last = [] if fresh else lookup(memory, 'last', [])
    prev = g if fresh else lookup(memory, 'grid', g)
    older = g if fresh else lookup(memory, 'older', g)
    def at(x, y):
        return g[y][x]
    def inside(p):
        return all([p[0] > 0, p[0] < w - 1, p[1] > 0, p[1] < h - 1])
    def changed(a, b):
        if w > 2:
            if h > 2:
                return len(in_region(pixel_changes(a, b), 1, 1, w - 2, h - 2)) > 0
            return False
        return False
    idle = 0 if fresh else 0 if changed(prev, g) else 1 + lookup(memory, 'idle', 0)
    def brief(a, b):
        if all([w > 2, h > 2]):
            ds = pixel_changes(a, b)
            n = len(ds)
            prefix = ds if n <= 40 else map(lambda i: ds[i], range(40))
            return in_region(prefix, 1, 1, w - 2, h - 2)
        return []
    def box(ps):
        return bounds(ps)
    budget = view['probe_steps_left']
    def advanced(v):
        if v['levels'] > lev:
            return True
        return v['state'] == 'WIN'
    offsets = [[-1, -1], [0, -1], [1, -1], [-1, 0], [1, 0], [-1, 1], [0, 1], [1, 1]]
    def site(p, q):
        return [p[0] + 8 * q[0], p[1] + 8 * q[1]]
    def color(p):
        return at(p[0], p[1])
    def key(p, q):
        return at(p[0] + 2 * q[0], p[1] + 2 * q[1])
    def cell(p):
        return [6, 1 + p[0], 1 + p[1]]
    def panel_at(p):
        x = p[0]
        y = p[1]
        if all([x >= 10, y >= 10, x + 10 < w, y + 10 < h]):
            c = at(x, y)
            if contains([0, 2], at(x - 1, y)):
                if contains([0, 2], at(x, y - 1)):
                    if at(x - 4, y) == 4:
                        if (
                            all([contains([8, 12], c), at(x + 1, y) == c, at(x, y + 1) == c, at(x + 1, y + 1) == c,
                                contains([0, 2], at(x + 2, y)), at(x + 4, y) == 4, at(x, y - 4) == 4, at(x, y + 4) == 4])
                        ):
                            return (
                                all(lambda q: all([contains([0, 2], key(p, q)), contains([8, 9, 12], color(site(p, q)))]),
                                  offsets)
                            )
                        return False
                    return False
                return False
            return False
        return False
    def findpanels(c):
        ps = points(g, c)
        if len(ps) <= 1800:
            return filter(panel_at, ps)
        return []
    savedpanels = [] if fresh else lookup(memory, 'panels', [])
    panels = (
        (filter(panel_at, savedpanels) if savedpanels
          else let([a, findpanels(8), b, findpanels(12), n, len(a)],
            map(lambda i: a[i] if i < n else b[i - n], range(n + len(b))))
          if all([t < 2, fuel_left() > 350000]) else []) if clickonly else []
    )
    dual = (
        (True if lookup(put(memory, 'dual', False) if fresh else memory, 'dual', False)
          else any(lambda p: any(lambda q: color(site(p, q)) == 20 - color(p), offsets), panels))
        if panels else False
    )
    def edits(p):
        base = color(p)
        alt = 20 - base if dual else 9
        sites = map(lambda q: [site(p, q), q], offsets)
        todo = (
            filter(lambda pair: let([s, pair[0]], False if contains(panels, s)
                else let([c, color(s)],
                  let([want, base if key(p, pair[1]) == 0 else alt], False if c == want
                    else all(lambda b: let([dx, s[0] - b[0], dy, s[1] - b[1]],
                        (let([bc, color(b)], want == (bc if key(b, [dx // 8, dy // 8]) == 0 else 20 - bc))
                        if (dy % 8 == 0 if dx % 8 == 0 else False) else True)
                        if (abs(dy) <= 8 if abs(dx) <= 8 else False) else True), panels) if dual else True)
                  if (contains([8, 12], c) if dual else True) else False)), sites)
        )
        return map(lambda pair: cell(pair[0]), todo)
    pending = (
        (let([first_edits, edits(panels[0])], [first_edits] if first_edits
            else let([second_edits, edits(panels[1])], [second_edits] if second_edits
              else let([third_edits, edits(panels[2])], [third_edits] if third_edits
                else filter(lambda ms: ms, map(lambda i: edits(panels[i]), range(3, len(panels)))))
              if len(panels) > 2 else []) if len(panels) > 1 else []) if panels else [])
        if len(panels) <= 10 else []
    )
    panelmove = (
        ((let([ms, pending[0]], ms[idle % len(ms)]) if pending else [] if dual
            else cell(panels[(t + idle) % len(panels)])) if idle < 3 else []) if panels else []
    )
    caps = ([] if click else points(g, 12)) if axes else []
    cap = box(caps) if len(caps) == 10 else []
    body = (
        let([x, cap[0], y, cap[1]], ([x, y]
            if all(lambda i: at(x + i % 5, y + 2 + i // 5) == 9, range(15)) else [])
          if all([cap[2] - x == 4, cap[3] - y == 1, y + 4 < h]) else []) if cap else []
    )
    tokenraw = points(g, 0) if body else []
    token = (
        let([visible, filter(inside, tokenraw) if len(tokenraw) <= 12 else [], committed, False
            if fresh else lookup(memory, 'route', []) if lookup(memory, 'route-stage', 0) == 2 else False],
          [] if committed else visible)
    )
    stage = 1 if token else 2
    oldstage = 0 if fresh else lookup(memory, 'route-stage', 0)
    oldroute = (
        (let([parts, components(g, 0, 0, w - 1, h - 1), pieces,
              filter(lambda p: all([p[0] == 5, p[1] >= 18, p[1] <= 180]), parts), silhouettes,
              filter(lambda p: all([p[0] == 11, p[1] >= 18, p[1] <= 200]), parts), rails,
              filter(lambda p: p[0] == 10, parts)],
            let([left, rails[0], low, left[3], high, left[5], step, 1 + (high - low), mid,
                (low + high) // 2, wide, sum(map(lambda p: 1 + (p[4] - p[2]), rails)), ht, lambda p: p[5]
                - p[3], wd, lambda p: p[4] - p[2], first_tall, ht(pieces[0]) > ht(pieces[1]), a,
                pieces[0 if first_tall else 1], b, pieces[1 if first_tall else 0], mates,
                lambda p: filter(lambda q: all([ht(p) == ht(q), wd(p) == wd(q)]), silhouettes), aa, mates(a),
                bb, mates(b)], let([u, aa[0], d, aa[1], v, bb[0], e, bb[1], seam, u[3] + d[5], axis_y,
                  seam // 2, rail_dy, axis_y - mid, ax, u[2] - a[2], bx, v[2] - b[2], ay, d[3] - a[3], by, e[3]
                  - b[3]], let([toggle, 1 + abs(rail_dy) // step, drop_a, toggle + 1 + abs(ax) // step, select_b,
                    drop_a + ay // step, drop_b, select_b + 1 + abs(bx) // step, phase,
                    lambda s: [6, 1 + left[2], mid] if s == 0 else [1] if s < toggle else [5] if s == toggle
                    else ([3] if ax < 0 else [4]) if s < drop_a else [2] if s < select_b
                    else [6, 1 + b[2], 1 + b[3]] if s == select_b else ([3] if bx < 0 else [4]) if s < drop_b
                    else [2]], map(phase, range(drop_b + by // step)))
                if all([seam % 2 == 0, seam == v[3] + e[5], u[2] == d[2], v[2] == e[2], u[5] < axis_y,
                    d[3] > axis_y, v[5] < axis_y, e[3] > axis_y, rail_dy < 0, ay > 0, by > 0,
                    all(lambda z: z % step == 0, [rail_dy, ax, bx, ay, by])]) else [])
              if all([step % 2 == 1, step <= 5, wide >= w // 2, left[2] <= 1, ht(a) > ht(b), len(aa) == 2,
                  len(bb) == 2, all(lambda r: all([r[3] == low, r[5] == high]), rails)]) else [])
            if all([len(pieces) == 2, len(silhouettes) == 4, len(rails) >= 1, len(rails) <= 4]) else [])
          if all([axes, click, contains(acts, 5), w >= 20, h >= 20, fuel_left() > 220000]) else [])
        if fresh else lookup(memory, 'route', [])
    )
    build = all([stage != oldstage, fuel_left() > 800000]) if body else False
    route = (
        let([sx, body[0], sy, body[1], ox, sx % 5, oy, sy % 5, nx, (w - ox) // 5, ny, (h - 4 - oy) // 5,
            ids, range(nx * ny), tx, lambda i: ox + 5 * (i % nx), ty, lambda i: oy + 5 * (i // nx), start,
            sx // 5 + nx * (sy // 5), ink, [] if token
            else filter(lambda p: p[1] < h - 12 if p[0] >= 5 else False, points(g, 9)), top,
            min(map(lambda p: p[1], ink)) if ink else -10, motif, filter(lambda p: p[1] < top + 4, ink),
            goal, box(token) if token else (box(motif) if len(motif) <= 16 else []) if motif else [],
            targets, filter(lambda i: let([x, tx(i), y, ty(i)],
                all([goal[0] >= x, goal[2] < x + 5, goal[1] >= y, goal[3] < y + 5])), ids) if goal else []],
          let([end, targets[0], ex, tx(end), ey, ty(end), open,
              map(lambda i: let([x, tx(i), y, ty(i)], True if i == start
                  else let([tile, region(g, x, y, 5, 5), plain, count_of(tile, 0) + count_of(tile, 1)
                    + count_of(tile, 3) == 25], True if plain else False if token
                    else all(lambda j: let([c, tile[j]], True if contains([0, 1, 3], c)
                    else let([b, y + j // 5], sy <= b if contains([4, 11], c)
                    else let([a, x + j % 5], all([a >= ex - 2, a <= ex + 6, b >= ey - 2, b <= ey + 6]))
                    if contains([5, 9], c) else False)), range(25))) if x > 3 else False), ids), ns,
              grid_edges(nx, open), ds, map(lambda d: 999 if d < 0 else 999 if d > 24 else d,
                distances_to(ns, [end]))], ([ox, oy, nx, ds] if ds[start] < 999 else [])
            if contains(ids, start) else []) if len(targets) == 1 else []) if build else oldroute
    )
    mazemove = (
        ((let([x, body[0], y, body[1], nx, route[2], ds, route[3], i, x // 5 + nx * (y // 5), ns,
                [i - nx, i + nx, i - 1, i + 1], opts,
                let([eligible,
                    lambda k: let([j, ns[k]], (last != axis[k] if idle > 0 else True)
                    if all([j >= 0, j < len(ds), abs(i % nx - j % nx) <= 1]) else False), neighbors,
                    filter(eligible, range(4)), descending, filter(lambda k: ds[ns[k]] < ds[i], neighbors)],
                  descending if descending else let([detours,
                    sort(map(lambda k: [ds[ns[k]], k], filter(lambda k: ds[ns[k]] < 999, neighbors)))],
                    let([k, detours[0][1], r, probe([axis[k]])],
                    let([v, r[0]], [k] if advanced(v) else [] if v['state'] == 'GAME_OVER' else [k]
                    if changed(g, v['grid']) else []) if r else []) if detours else [])
                  if all([idle == 1, ds[i] > 0, budget > 0, fuel_left() > 120000]) else [])
                if all([x % 5 == route[0], y % 5 == route[1], i < len(ds)]) else []], axis[opts[0]] if opts
              else []) if idle < 2 else []) if body else []) if route else []
    )
    def shape_for(gg, c, n):
        ps = points(gg, c)
        if len(ps) <= n:
            return filter(inside, ps)
        return []
    shape = ([] if mazemove else shape_for(g, 4, 180)) if axes else []
    oldgoal = [] if fresh else lookup(memory, 'goal', [])
    target = [] if oldgoal else shape_for(g, 11, 250) if len(shape) >= 9 else []
    sb = box(shape) if shape else []
    goal = (
        oldgoal if oldgoal else let([b, box(target), dx, b[0] - sb[0], dy, b[1] - sb[1]],
          (b if all(lambda p: at(dx + p[0], dy + p[1]) == 11, shape) else [])
          if all([dx + sb[2] == b[2], dy + sb[3] == b[3]]) else [])
        if all([len(shape) >= 9, len(shape) == len(target)]) else []
    )
    match = (True if sb else False) if goal else False
    oldcal = [] if fresh else lookup(memory, 'cal', [])
    calibrate = (False if oldcal else all([budget >= 4, fuel_left() > 100000])) if match else False
    cal = (
        map_checked(lambda m: let([r, probe([m]), v, r[0] if r else view, qs,
              shape_for(v['grid'], 4, 180)], [0, 0, True] if advanced(v)
            else let([b, box(qs)], [b[0] - sb[0], b[1] - sb[1], False]) if len(qs) == len(shape)
            else [0, 0, False]), axis) if calibrate else oldcal
    )
    dx = goal[0] - sb[0] if match else 0
    dy = goal[1] - sb[1] if match else 0
    dist = abs(dx) + abs(dy)
    ranks = (
        sort(map(lambda i: let([c, cal[i], cost, abs(dx - c[0]) + abs(dy - c[1])],
              [-1 if c[2] else dist if (last == axis[i] if idle > 0 else False) else cost, i]),
            range(len(cal)))) if match else []
    )
    align = (
        let([ordinary, let([p, ranks[0]], axis[p[1]] if p[0] < dist else []) if ranks else [], steer,
            let([rail, filter(lambda x: all([at(x, 0) == 10, at(x, 2) == 10, at(x, h - 2) == 10]),
                  range(1, w - 1)), piece, lambda gg,
                c: let([ps, points(gg, c)], in_region(ps, 0, 0, w - 1, h - 1) if len(ps) <= 180 + h else []),
                a, piece(g, 4) if len(rail) >= 2 else [], b, piece(g, 11) if len(a) >= 18 else []],
              let([u, box(a), v, box(b), extent, lambda q: q[3] - q[1], xmid, lambda q: q[0] + q[2], ym,
                  lambda q: v[1] - q[1], xm, lambda q: xmid(v) - xmid(q), ygap, ym(u), xgap, xm(u), pp, []
                  if fresh else piece(prev, 4), old, box(pp) if pp else u, vertical, [1] if ygap < 0 else [2],
                  horizontal, [3] if xgap < 0 else [4], lastx, contains([[3], [4]], last), xdelta, xmid(u)
                  - xmid(old), reversed, (False if xdelta == 0 else (xdelta > 0) != (last == [4])) if lastx
                  else False, side, ([4] if horizontal == [3] else [3]) if reversed else horizontal, run,
                  ((vertical if abs(ygap) < abs(ym(old)) else []) if last == vertical else vertical)
                  if ygap != 0 else (([] if xdelta == 0 else [] if abs(xdelta) > 2 * abs(xgap) else side)
                    if lastx else side) if xgap != 0 else []],
                let([linked, piece(g, 5), linked_box, box(linked) if linked else [], coupled,
                    all([len(linked) >= 18, linked_box[1] == u[1], linked_box[3] == u[3]]) if linked_box
                    else False, holes, in_region(points(g, 0), linked_box[0], linked_box[1], 1
                    + (linked_box[2] - linked_box[0]), 1 + extent(linked_box)) if coupled else [], rail_hole,
                    at(1 + rail[0], 1) == 0 if coupled else False],
                  ([2] if holes else [5] if rail_hole
                    else (run if run
                    else let([choices, filter(lambda m: contains(acts, m[0]), [[5], [7], [1], [2], [3], [4]]),
                    metric, lambda q: abs(xm(q)) + 2 * abs(ym(q)), base, metric(u), tests,
                    sort(map_checked(lambda i: let([r, probe([choices[i]])],
                    let([nv, r[0]], [-100, i] if advanced(nv) else [999, i] if nv['state'] == 'GAME_OVER'
                    else let([ps, piece(nv['grid'], 4)],
                    let([q, box(ps)], [metric(q), i] if extent(q) == extent(v) else [999, i]) if len(ps) >= 18
                    else [999, i])) if r else [999, i]), range(len(choices))))
                    if (False if fresh else budget >= len(choices) if idle == 0 else False) else []],
                    let([best_test, tests[0]], choices[best_test[1]] if best_test[0] < base else []) if tests
                    else [])) if extent(u) == extent(v) else [])
                  if (all([ygap > 0, abs(xgap) <= 2, idle < 2]) if coupled else False)
                  else (run if run
                    else let([choices, filter(lambda m: contains(acts, m[0]), [[5], [7], [1], [2], [3], [4]]),
                    metric, lambda q: abs(xm(q)) + 2 * abs(ym(q)), base, metric(u), tests,
                    sort(map_checked(lambda i: let([r, probe([choices[i]])],
                    let([nv, r[0]], [-100, i] if advanced(nv) else [999, i] if nv['state'] == 'GAME_OVER'
                    else let([ps, piece(nv['grid'], 4)],
                    let([q, box(ps)], [metric(q), i] if extent(q) == extent(v) else [999, i]) if len(ps) >= 18
                    else [999, i])) if r else [999, i]), range(len(choices))))
                    if (False if fresh else budget >= len(choices) if idle == 0 else False) else []],
                    let([best_test, tests[0]], choices[best_test[1]] if best_test[0] < base else []) if tests
                    else [])) if extent(u) == extent(v) else [])) if all([len(b) >= 18, len(b) <= 180]) else [])
            if all([axes, click, contains(acts, 5), w >= 12, h >= 12, fuel_left() > 160000]) else []],
          steer if steer else let([band, points(g, 10)
              if all([axes, click, contains(acts, 5), w >= 12, h >= 12, fuel_left() > 140000]) else [], rail,
              let([bb, box(band)], all([bb[2] - bb[0] >= w // 2, bb[3] - bb[1] <= 5]))
              if len(band) >= w // 2 else False, piece, lambda gg,
              c: let([ps, points(gg, c)], in_region(ps, 0, 0, w - 1, h - 1) if len(ps) <= 350 else []), src,
              piece(g, 4) if rail else [], ink, piece(g, 11) if rail else [], slide,
              let([bb, box(src), first_p, src[0], shifts,
                  map(lambda p: [p[0] - first_p[0], p[1] - first_p[1]], ink), fits,
                  lambda d: let([x, d[0], y, d[1]], all(lambda p: at(x + p[0], y + p[1]) == 11, src)
                    if all([x + bb[0] >= 0, x + bb[2] < w - 1, y + bb[1] >= 0, y + bb[3] < h - 1]) else False),
                  goals, sort(map(lambda d: [abs(d[0]) + abs(d[1]), d], filter(fits, shifts)))],
                let([d, goals[0][1], gx, d[0], gy, d[1], mx, [3] if gx < 0 else [4], my, [1] if gy < 0
                    else [2], margin, goals[0][0], old_src, [] if fresh else piece(prev, 4), old_bb, box(old_src)
                    if old_src else bb, stalled, old_bb == bb if contains(axis, last) else False, guess, mx
                    if abs(gx) > abs(gy) else my, chosen, [5] if margin == 0
                    else ((([5] if gy == 0 else my) if guess == mx else [5] if gx == 0 else mx) if last == guess
                    else guess) if stalled else guess, tests,
                    sort(map_checked(lambda i: let([m, [[1], [2], [3], [4], [5]][i], r, probe([m])],
                    let([v, r[0]], [-1, i, m] if advanced(v) else [999, i, m] if v['state'] == 'GAME_OVER'
                    else let([ps, piece(v['grid'], 4)],
                    let([b, box(ps)], [abs(bb[0] + gx - b[0]) + abs(bb[1] + gy - b[1]), i, m]) if len(ps)
                    == len(src) else [999, i, m])) if r else [999, i, m]), range(5)))
                    if (budget >= 5 if stalled else False) else []],
                  let([best_local, tests[0]], best_local[2] if best_local[0] < margin else chosen) if tests
                  else chosen) if goals else []) if all([len(src) >= 18, len(ink) >= len(src)]) else [], select_p,
              let([ps, piece(g, 5), seeds, filter(lambda p: let([x, p[0], y, p[1]],
                    all([at(x + 2, y) == 5, at(x, y + 2) == 5, at(x - 1, y) != 5, at(x, y - 1) != 5])
                    if all([x > 0, y > 0, x + 2 < w - 1, y + 2 < h - 1]) else False), ps)],
                cell(seeds[idle % len(seeds)]) if seeds else []) if (not src if rail else False) else []],
            slide if slide else select_p if select_p else ordinary))
    )
    direct = (
        let([palette_side, lambda x: all([at(x, 0) == 9, at(x, 4) == 8, at(x, 8) == 12]), palette_board,
            ((True if palette_side(w - 1) else palette_side(0))
              if all([w >= 20, h >= 20, fuel_left() > 230000]) else False) if clickonly else False,
            constraint_move, let([zeros, points(g, 0), twos, points(g, 2), clue_at,
                lambda p: let([x, p[0], y, p[1]],
                  let([c, color(p)],
                    all(lambda q: let([a, x + 2 * q[0], b, y + 2 * q[1], k, at(a, b)],
                    all([contains([0, 2], k), k == at(a + 1, b), k == at(a, b + 1), k == at(a + 1, b + 1),
                    contains([9, 8, 12], color(site(p, q)))])), offsets)
                    if (((all([at(x, y - 4) == 4, at(x, y + 4) == 4, c == at(x + 1, y), c == at(x, y + 1), c
                    == at(x + 1, y + 1)]) if at(x + 4, y) == 4 else False) if at(x - 4, y) == 4 else False)
                    if contains([9, 8, 12], c) else False) else False)
                  if all([x >= 8, y >= 8, x + 9 < w, y + 9 < h]) else False), nz, len(zeros), count_keys, nz
                + len(twos), clues, filter(clue_at,
                  map(lambda i: let([q, zeros[i] if i < nz else twos[i - nz]], [q[0] + 2, q[1]]),
                    range(count_keys))) if count_keys <= 300 else [], count_clues, len(clues)],
              let([fits,
                  lambda s, c: all(lambda p: let([a, s[0] - p[0], b, s[1] - p[1]],
                    (c == color(p) if key(p, [a // 8, b // 8]) == 0 else c != color(p))
                    if all([abs(a) <= 8, abs(b) <= 8, a % 8 == 0, b % 8 == 0]) else True), clues), sites,
                  map(lambda i: site(clues[i // 8], offsets[i % 8]), range(8 * count_clues)), repairs,
                  filter(lambda s: False if contains(clues, s) else False if fits(s, color(s))
                    else any(lambda c: fits(s, c), [9, 8, 12]), sites)],
                (cell(repairs[idle % len(repairs)]) if idle < 3 else []) if repairs else [])
              if all([count_clues > 0, count_clues <= 7]) else []) if palette_board else []], route[t]
          if (((t < len(route) if idle < 2 else False) if click else False) if axes else False)
          else constraint_move if constraint_move else panelmove if panelmove else mazemove if mazemove
          else align if align else let([targets,
              let([ship, points(g, 9), blocks, points(g, 14)],
                let([b, box(ship), sx, (b[0] + b[2]) // 2, sy, b[1], centers,
                    filter(lambda p: let([x, p[0], y, p[1]],
                    all([at(x - 2, y) == 14, at(x + 2, y) == 14, at(x, y - 2) == 14, at(x, y + 2) == 14,
                    at(x - 2, y - 2) != 14, at(x + 2, y + 2) != 14])
                    if all([x >= 2, x + 2 < w, y >= 2, y + 2 < sy]) else False), blocks)],
                  let([local, centers if centers
                    else filter(lambda p: let([x, p[0], y, p[1]],
                    all([at(x - 2, y) == 14, at(x + 2, y) == 14, at(x, y - 2) == 14, at(x, y + 2) == 14,
                    at(x - 2, y - 2) != 14, at(x + 2, y + 2) != 14])
                    if all([x >= 2, x + 2 < w, y >= 2, y + 2 < h - 1, y + 2 >= sy]) else False), blocks)],
                    sort(map(lambda p: let([x, p[0], y, p[1], m, [6, x, y]],
                    [abs(sy - y) + ((h if idle > 0 else 0) if last == m else 0), abs(sx - x), m]), local))))
                if all([len(ship) == 6, len(blocks) <= 420]) else [])
              if all([click, contains(acts, 3), contains(acts, 4), contains(acts, 7), not contains(acts, 1),
                  not contains(acts, 2), fuel_left() > 120000]) else []], targets[0][2] if targets
            else let([steer, let([ship, points(g, 9), blue, points(g, 11)],
                  let([b, box(ship), y, b[1], mid, (b[0] + b[2]) // 2, rows,
                    filter(lambda r: let([open, filter(lambda x: at(x, r) == 10, range(w))], len(open) <= w // 2
                    if open else False), range(max([1, y - 14]), max([1, y - 1])))],
                    let([r, max(rows), lanes,
                    filter(lambda x: all([at(x - 1, r) == 10, at(x, r) == 10, at(x + 1, r) == 10]),
                    range(1, w - 1)), ranked, sort(map(lambda x: [abs(x - mid), x], lanes))],
                    let([d, ranked[0][1] - mid], [6, mid, y + 1] if d == 0 else [3] if d < 0 else [4]) if ranked
                    else []) if rows else []) if all([len(ship) == 6, len(blue) == 2]) else [])
                if all([click, contains(acts, 3), contains(acts, 4), contains(acts, 7), not contains(acts, 1),
                    not contains(acts, 2), fuel_left() > 150000]) else []], steer if steer
              else let([binary_move,
                  (let([marks, points(g, 6), ink2, points(g, 2)],
                    let([solid, lambda x, y, c: region(g, x, y, 2, 2) == [c, c, c, c], tiles,
                    map(lambda p: [p[0], p[1] + 2],
                    filter(lambda p: let([x, p[0], y, p[1]],
                    ((let([c, at(x, y + 2)], solid(x, y + 2, c) if contains([11, 14], c) else False)
                    if solid(x, y, 6) else False) if all([at(x - 1, y) != 6, at(x, y - 1) != 6]) else False)
                    if all([x > 0, y > 0, x + 1 < w, y + 3 < h]) else False), marks)), seeds2,
                    filter(lambda p: let([x, p[0], y, p[1]],
                    (solid(x, y, 2) if all([at(x - 1, y) != 2, at(x, y - 1) != 2]) else False)
                    if all([x > 0, y > 0, x + 1 < w, y + 1 < h]) else False), ink2), rawclues,
                    map(lambda i: let([p, seeds2[i // 8], j, i % 8, q, offsets[j]],
                    [p[0] - 2 * q[0], p[1] - 2 * q[1], j]), range(8 * len(seeds2))), binary_clues,
                    map(lambda r: [r[0], r[1]], filter(lambda r: let([x, r[0], y, r[1], p, [x, y]],
                    let([c,
                    color(p)], ((False if contains(tiles, p) else False
                    if any(lambda i: key(p, offsets[i]) == 2, range(r[2]))
                    else all(lambda q: let([a, x + 2 * q[0], b, y + 2 * q[1], k, at(a, b)],
                    ((True if k == 3 else contains(tiles, site(p, q))) if solid(a, b, k) else False)
                    if contains([0, 2, 3], k) else False), offsets)) if solid(x, y, c) else False)
                    if contains([11, 14], c) else False) if all([x >= 2, y >= 2, x + 3 < w, y + 3 < h]) else False),
                    rawclues)), nc2, len(binary_clues)],
                    let([repairs2,
                    filter(lambda s: let([c, color(s), votes,
                    map(lambda p: let([dx2, s[0] - p[0], dy2, s[1] - p[1]],
                    let([k, key(p, [dx2 // 8, dy2 // 8])], color(p) if k == 0 else 25 - color(p) if k == 2 else
                    -1) if all([abs(dx2) <= 8, abs(dy2) <= 8, dx2 % 8 == 0, dy2 % 8 == 0]) else -1), binary_clues)],
                    not contains(votes, c) if contains(votes, 25 - c) else False), tiles)],
                    let([ranked, sort(map(lambda p: [0 - p[1], p[0], p], repairs2))],
                    cell(ranked[idle % len(ranked)][2])) if repairs2 else []) if all([nc2 > 0, nc2 <= 12])
                    else []) if all([len(marks) >= 8, len(marks) <= 256, len(ink2) <= 160]) else [])
                    if all([idle < 3, fuel_left() > 250000]) else []) if clickonly else []], binary_move
                if binary_move else let([ink, points(g, 2), seeds,
                    filter(lambda p: all([p[0] % 2 == 0, p[1] % 2 == 0]), ink) if len(ink) <= 256 else [],
                    candidates, map(lambda i: let([p, seeds[i // 8], j, i % 8, q, offsets[j]],
                    [p[0] - 2 * q[0], p[1] - 2 * q[1], j]), range(8 * len(seeds))), clues,
                    map(lambda r: [r[0],
                    r[1]], filter(lambda r: let([x, r[0], y, r[1], p, [x, y]],
                    let([c, color(p)],
                    (False if any(lambda j: key(p, offsets[j]) == 2, range(r[2]))
                    else all(lambda q: let([a, x + 2 * q[0], b, y + 2 * q[1], k, at(a, b)], region(g, a, b, 2, 2)
                    == [k, k, k, k] if contains([0, 2, 3], k) else False), offsets))
                    if (region(g, x, y, 2, 2) == [c, c, c, c] if contains([14, 15], c) else False) else False)
                    if all([x >= 2, y >= 2, x + 3 < w, y + 3 < h]) else False), candidates)), nc, len(clues)],
                  let([sites, map(lambda i: site(clues[i // 8], offsets[i % 8]), range(8 * nc)), desire,
                    lambda s, p: let([dx, s[0] - p[0], dy, s[1] - p[1]],
                    let([k, key(p, [dx // 8, dy // 8])], color(p) if k == 0 else 29 - color(p) if k == 2 else -1)
                    if all([abs(dx) <= 8, abs(dy) <= 8, dx % 8 == 0, dy % 8 == 0]) else -1), repairs,
                    filter(lambda s: let([c, color(s)],
                    let([votes, map(lambda p: desire(s, p), clues)], not contains(votes, c)
                    if contains(votes, 29 - c) else False) if contains([14, 15], c) else False)
                    if (not contains(clues, s) if inside(s) else False) else False, sites)],
                    cell(repairs[idle % len(repairs)]) if repairs else []) if all([nc > 0, nc <= 10]) else [])
                if ((fuel_left() > 300000 if idle < 3 else False) if clickonly else False) else []))))
    )
    def legal(m):
        if vector_q(m):
            if len(m) == 1:
                if m[0] == 6:
                    return False
                return contains(acts, m[0])
            if len(m) == 3:
                return all([click, m[0] == 6, contains(range(w), m[1]), contains(range(h), m[2])])
            return False
        return False
    def valid(p):
        if vector_q(p):
            if all([len(p) > 0, len(p) <= 32]):
                return all(legal, p)
            return False
        return False
    queue = [] if fresh else lookup(memory, 'queue', [])
    cursor = 0 if fresh else lookup(memory, 'cursor', 0)
    queued = (
        False if direct else (legal(queue[cursor]) if idle < 2 else False) if cursor < len(queue) else False
    )
    need = False if direct else not queued
    def edge_at(p):
        x = p[0]
        y = p[1]
        if all([y > 0, y + 3 < h, contains([0, w - 4], x), w - 4 >= 0]):
            return all([at(x + 3, y) == 9, at(x, y + 3) == 9, at(x + 3, y + 3) == 9, at(x, y - 1) != 9])
        return False
    oldedge = [] if fresh else lookup(memory, 'edges', [])
    edgepoints = (([] if oldedge else points(g, 9)) if clickonly else []) if need else []
    edges = oldedge if oldedge else filter(edge_at, edgepoints) if len(edgepoints) <= 160 else []
    edgemoves = map(cell, edges)
    er = 0 if fresh else lookup(memory, 'edgeclock', 0)
    ei0 = 0 if fresh else lookup(memory, 'edgeidx', 0)
    switch = (True if idle > 0 else er >= (5 if len(edges) <= 2 else 3)) if er > 0 else False
    ei = ei0 + 1 if switch else ei0
    edge = (
        let([feed, let([tabs, sort(map(lambda p: [p[1], p[0], p], edges)), a, tabs[0][2], b, tabs[1][2],
                c, tabs[2][2], d, tabs[3][2], yb, b[1], yc, c[1], yd, d[1]],
              let([marks, points(g, 14)],
                let([upper, filter(lambda p: p[1] < yd, marks), lower, filter(lambda p: p[1] >= yd + 8, marks),
                    shelf, region(g, 0, yd - 4, w, 1)],
                  let([stock, count_of(region(g, 0, yb + 4, w, 1), 0)], cell(d) if stock >= 4 else cell(b))
                  if all([len(upper) == 8, len(lower) == 12, count_of(shelf, 5) >= w // 2]) else [])
                if len(marks) == 20 else []) if all([a[0] == 0, b[0] == 0, c[0] == 0, d[0] == 0, yb - a[1] == 8,
                  yc - yb == 12, yd - yc == 8, yd + 8 < h]) else [])
            if (len(edges) == 4 if clickonly else False) else []], feed if feed
          else let([nc, len(edgemoves), amber, points(g, 14)
              if all([nc >= 3, nc <= 6, fuel_left() > 250000]) else [], metric_data,
              let([bb, box(amber), cut, (bb[1] + bb[3]) // 2, up, filter(lambda p: p[1] <= cut, amber), down,
                  filter(lambda p: p[1] > cut, amber)],
                ([cut, len(up), len(down)] if box(down)[1] - box(up)[3] >= 5 else [])
                if all([len(up) >= 4, len(down) >= 4]) else []) if all([len(amber) >= 8, len(amber) <= 40])
              else [], gap, lambda ps: let([cut, metric_data[0], up, filter(lambda p: p[1] <= cut, ps), down,
                  filter(lambda p: p[1] > cut, ps)],
                let([a, box(up), b, box(down)], abs(a[0] + a[2] - (b[0] + b[2])))
                if all([len(up) == metric_data[1], len(down) == metric_data[2]]) else 999) if len(ps)
              == len(amber) else 999, current, gap(amber) if metric_data else 999, before,
              gap(points(prev, 14)) if (False if fresh else contains(edgemoves, last) if metric_data
                else False) else 999, repeat_good, current < before if before < 999 else False, lookahead,
              (False if repeat_good else all([current > 0, budget >= 3 * nc, fuel_left() > 220000]))
              if metric_data else False, steer, last if repeat_good
              else let([tests,
                  sort(map_checked(lambda i: let([m, edgemoves[i], r, probe([m, m])],
                    let([scores,
                    map(lambda v: -1 if advanced(v) else 999 if v['state'] == 'GAME_OVER'
                    else gap(points(v['grid'], 14)), r)], [min(scores), i] if scores else [999, i]) if r
                    else [999, i]), range(nc))), winner, tests[0]], edgemoves[winner[1]] if winner[0] < current
                else []) if lookahead else let([amber, points(g, 14), blue, points(g, 11), marker, 14
                  if all([len(amber) >= 8, len(amber) <= 40]) else 11, ps, amber if marker == 14 else blue,
                  measure, lambda qs, split: let([a, filter(lambda p: p[1] <= split, qs), b,
                    filter(lambda p: p[1] > split, qs)],
                    let([aa, box(a), bb, box(b)], abs(aa[0] + aa[2] - (bb[0] + bb[2])) if bb[1] - aa[3] >= 5 else
                    -1) if all([len(a) >= 4, len(b) >= 4]) else -1)],
                let([bb, box(ps), split, (bb[1] + bb[3]) // 2, gap, measure(ps, split), oldgap, -1 if fresh
                    else measure(points(prev, marker), split)],
                  (let([ranked,
                    sort(map_checked(lambda i: let([r, probe([edgemoves[i]])],
                    let([v, r[0]], [-100, i] if advanced(v) else [gap, i] if v['state'] == 'GAME_OVER'
                    else let([qs, points(v['grid'], marker), d, measure(qs, split) if len(qs) == len(ps) else -1],
                    [gap if d < 0 else d, i])) if r else [gap, i]), range(len(edgemoves)))), best_edge, ranked[0]],
                    edgemoves[best_edge[1]] if best_edge[0] < gap else [])
                    if (not contains(edgemoves, last) if oldgap > gap else True) else []) if gap > 0 else [])
                if all([len(ps) >= 8, len(ps) <= 40]) else [])
              if all([len(edgemoves) >= 3, len(edgemoves) <= 8, budget >= len(edgemoves),
                  fuel_left() > 260000]) else []], steer if steer
            else let([nedge, len(edgemoves), ordinary, edgemoves[nedge - 1 - ei % nedge], marks,
                let([amber, points(g, 14), blue, points(g, 11)], [14, amber]
                  if all([len(amber) >= 8, len(amber) <= 40]) else [11, blue]
                  if all([len(blue) >= 8, len(blue) <= 40]) else []) if nedge > 2 else []],
              let([ps, marks[1], bounds, box(ps), split, (bounds[1] + bounds[3]) // 2, gap,
                  lambda qs: let([upper, filter(lambda p: p[1] <= split, qs), lower,
                    filter(lambda p: p[1] > split, qs)],
                    let([a, box(upper), b, box(lower)], abs(a[0] + a[2] - (b[0] + b[2])) if b[1] - a[3] >= 5 else
                    -1) if all([len(upper) >= 4, len(lower) >= 4]) else -1) if all([len(qs) >= 8, len(qs) <= 40])
                  else -1, nowgap, gap(ps), lastids, filter(lambda i: last == edgemoves[i], range(nedge))],
                let([oldgap, gap(points(prev, marks[0]))], last
                  if (True if oldgap > nowgap else (idle == 0 if nowgap == 0 else False) if nowgap == oldgap
                    else False) else edgemoves[(lastids[0] - 1 + nedge) % nedge]) if all([nowgap >= 0, lastids])
                else ordinary) if marks else ordinary))) if edgemoves else []
    )
    scan = (31 + t * 103) % (w * h)
    scatter = [6, scan % w, scan // w]
    def anchor(c):
        ps = points(g, c)
        n = len(ps)
        if n > 0:
            a = ps[n // 2]
            b = ps[n // 4]
            z = ps[n * 3 // 4]
            return [n + 2000 if n > 640 else n, [6, a[0], a[1]], [6, b[0], b[1]], [6, z[0], z[1]]]
        return []
    anchors = (
        (([] if edge else sort(filter(lambda a: a, map(anchor, range(16)))) if fuel_left() > 45000
            else []) if click else []) if need else []
    )
    n = len(anchors)
    clicks = (
        edgemoves if edgemoves else map(lambda k: let([j, t + k], anchors[j % n][1 + j // n % 3]),
          range(min([n, 5]))) if anchors else [scatter]
    )
    options = ((append(simple, clicks[0]) if simple else clicks) if click else simple) if need else []
    calls = lookup(memory, 'calls', 0)
    asked = -12 if fresh else lookup(memory, 'asked', -12)
    ask = (
        all([fuel_left() > 550000, view['workers_left'] > 0, calls < 6, t - asked >= 9, t >= 6 if edge
            else True]) if need else False
    )
    left = budget - 4 if calibrate else budget
    test = (
        (((True if fresh else ask) if edge else True if t < 2 else ask)
          if all([left >= len(options), fuel_left() > 100000]) else False) if options else False
    )
    trials = (
        map_checked(lambda m: let([r, probe([m]), v, r[0] if r else view, ng, v['grid'], st, v['state'],
              score, -100 if advanced(v) else 100 if st == 'GAME_OVER'
              else (0 if fresh else 0 if changed(older, ng) else 30) if changed(g, ng) else 50],
            [m, score, brief(g, ng)]) if fuel_left() > 60000 else [m, 100, []], options) if test else []
    )
    order = sort(map(lambda i: [trials[i][1], (t + i) % len(trials), i], range(len(trials))))
    best = order[0] if order else [100, 0, 0]
    instant = best[0] < 0
    wm = (
        put(put(put(put(put(memory, 'last_move', last), 'idle', idle), 'trials', trials),
            'live_changes', brief(prev, g)), 'grid', prev)
        if ((False if instant else True if fresh else ask) if need else False) else memory
    )
    cached = (
        skill('visual-solver') if all([fresh, need, not instant, not edge, fuel_left() > 550000]) else None
    )
    reuse = try_worker(cached, view, wm) if cached else None
    usecache = valid(reuse)
    hire = all([ask, not instant, not usecache, fuel_left() > 550000])
    team = (
        delegate([['visual-solver', 'Write one complete checked defprog, preferably under 700 source tokens, returning [] or up to 12 legal move vectors. No effects. Solve a short subgoal from measured geometry and movement evidence. Never key on level number or fixed coordinates. Separate border timers from playfield changes; use points, not whole-grid Lisp scans. Use lookup with a default, binary arithmetic, min/max of vectors, and only listed primitives. Close all delimiters.',
              [last, idle, brief(prev, g), trials, queue, cursor, edgemoves]]]) if hire else []
    )
    worker = team[0] if team else None
    proposal = reuse if usecache else try_worker(worker, view, wm) if worker else None
    accepted = valid(proposal)
    plan = proposal if accepted else queue if queued else []
    pi = 0 if accepted else cursor
    walk = simple[(t // 3 + t // 11) % len(simple)] if simple else []
    explore = (
        ((clicks[0] if t % 4 == 0 else walk) if simple else scatter if t % 7 == 6 else clicks[0])
        if click else walk
    )
    fallback = edge if edge else options[best[2]] if best[0] < 30 else explore
    move = options[best[2]] if instant else direct if direct else plan[pi] if plan else fallback
    m1 = put(put(put(memory, 'level', lev), 'turn', t + 1), 'idle', idle)
    m2 = put(put(put(m1, 'grid', g), 'older', prev), 'last', move)
    m3 = put(put(put(put(m2, 'goal', goal), 'cal', cal), 'route', route), 'panels', panels)
    m4 = put(put(m3, 'calls', calls + 1 if hire else calls), 'asked', t if hire else asked)
    m5 = put(put(m4, 'queue', [] if instant else plan), 'cursor', 0 if instant else pi + 1 if plan else 0)
    m6 = (
        put(put(put(m5, 'edges', edges), 'edgeidx', ei), 'edgeclock',
          ((1 if switch else er + 1) if edge == move else 0) if edge else 0)
    )
    m7 = put(put(m6, 'route-stage', stage if build else oldstage), 'dual', dual)
    return (
        do((remember_skill('visual-solver', worker) if worker else None) if accepted else None,
          ([move, m7] if move else None) if fuel_left() > 400000 else None)
    )
