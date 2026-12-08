# ARC efficiency experiment

## Final results

Articoder promoted twenty revisions. The latest, `dbbbce2c`, won one of five practice games and cleared 13 of 37 levels in fresh confirmation. It reached the third level clear on `ar25` on move 71. Every deployed revision and the starting policy cleared 0 of 12 levels on the two held-out games. All 42 held-out game trials passed independent replay.

The first fresh confirmation comparison scored the starting policy at 12/37 and the final policy scored 13/37. Both confirmations won `ft09`. Worker replies are freshly drawn for each confirmation. On a fixed five-game engine workload, the final checkout took a median 5.77 CPU seconds in three runs. The starting engine previously took 14.23 seconds on the same workload. Each final replay reproduced 568 live moves, 535 probe SDK steps, nine recorded worker replies, the checked fuel counts and the public frames.

In round 11, Articoder revised the maze tile classifier. On `ls20` it reached the same confirmed level on move 13 using 390,710 instructions, down from 433,397. In round 12 it used `in-region` to detect changes in the playfield. Its five confirmation games used 5,307,620 instructions in total through their respective last clears, compared with 5,314,278 for the parent.

In round 13, the policy reached the second `vc33` clear in ten moves using 31,111 checked instructions, down from 45,995 on the same fresh confirmation draw. Round 15 reduced the cost of completing all six `ft09` levels in 75 moves from 3,988,736 to 3,833,064 instructions. Round 16 changed how the policy scans five-by-five tiles and reached the first `ls20` clear on move 13 using 300,699 instructions, down from 390,566.

In rounds 19 and 20, Articoder wrote maze experiments that inferred a graph from public pixels and exhausted their per-decision fuel while repeatedly updating distances. Running its same graphs through `distances-to` reproduced both 16-move experiments within the existing fuel allowance. In round 21, Articoder then used that operation in its deployed policy on the first trainer call. The confirmed first `ls20` clear still took 13 moves and used 139,358 instructions, down from 300,699. In six alternating replays per policy, median CPU time through the clear fell from 0.133 to 0.095 seconds. The complete 79-move episode fell from 0.339 to 0.259 seconds. The moves and frame hashes matched throughout.

In round 23, Articoder replaced repeated pixel lookups with a checked two-by-two region comparison. Its confirmed six-level win on `ft09` took the same 75 moves and 3,584,928 instructions, down 6.5% from 3,833,064. This was also the first live round to use the incumbent binding index. The median of its 16 indexed trainer requests was 23,823 input tokens. The median of its 13 full-source requests was 34,735. The two groups include different experiments.

Independently replaying 449 archived practice branches across three games recovered a third `ar25` clear from round 20. Two of that round’s branches reached the third clear, on moves 101 and 102. The shorter path shares its first 32 moves and frame hashes with the deployed policy. On move 33 they chose different points on the same screen. The deployed policy cleared two levels. Subsequent trainers can compare those public observations and probe the same choice.

Round 25 improved the confirmed second clear on `ar25`. Articoder added a rule that checks two pieces’ vertical extents and looks for holes in the linked piece. The rule reduced live moves from 31 to 30, worker calls from one to zero, and SDK steps for probes from 237 to 76. Including the live moves and independent replay, total SDK steps through the clear fell from 299 to 136. Checked instructions increased from 420,117 to 492,843. Six alternating replays per policy reproduced every move and frame hash. Median CPU time fell from 0.300 to 0.233 seconds with the recorded worker reply available locally.

In round 26, Articoder moved repeated panel lookups out of an inner loop. The confirmed `ft09` win took 75 moves and 3,570,293 checked instructions, down from 3,584,928. The round also produced a fifteen-frame measurement that exhausted its instruction allowance. Reproducing the same row geometry with `grid-bands` took 314 instructions. Decoding its 12,092-byte result reproduced the learner’s original 23,095-byte result exactly.

Round 29 tested the deployed harness near the third `ar25` clear found by practice probes. With fresh memory and zero workers it cleared the level from one move back. From two moves back it chose `[1], [1]`. The verified finishing moves were `[5], [2]`. The official policy still cleared two levels from the initial position.

A separate replay tested the cost of building a four-neighbor graph from the harness’s own passability mask. An `ls20` measurement written by Articoder in round 29 required 101,299 checked instructions with its original graph construction. Using `grid-edges` produced the same result in 23,123 instructions, within the 65,536-instruction allowance. In a local policy comparison, replacing the adjacency construction preserved all 79 moves and frame hashes.

Rounds 30–32 used 110 trainer calls to investigate practice games without submitting a candidate. In round 33 the trainer also saw how much of its remaining budget one similar fresh worker draw might consume. It submitted two edits. The second retained the parent's instruction counts on four games and reduced the confirmed 75-move `ft09` win from 3,570,293 to 3,551,899 checked instructions. The edited search stops once it finds a usable edit among the first three panels. Across six alternating replays per policy, median CPU time rounded to 0.969 seconds for both. Every move, public frame hash and instruction count reproduced its corresponding confirmation receipt.

In round 34, Articoder revised its own maze planner to use `grid-edges`. Its first candidate reduced instructions through the first `ls20` clear but added 411 SDK steps for probes during the full episode, so it failed the training comparison. The second candidate preserved the four other confirmation games’ scores and instruction counts. On `ls20` it again cleared the first level on move 13, using 118,457 instructions versus 139,358 for the parent, a 15.0% reduction.

Replaying all five fresh confirmation games through their last clear showed where the evaluated Lisp expressions spent their fuel. On `ft09`, computing the binding `direct` took 3,134,708 of 3,551,899 instructions. Computing `pending`, the search shortened in round 33, took 97,617. On `ar25`, `align` took 359,499 of 492,843 instructions. Forty alternating profiled and ordinary runs reproduced the recorded moves, frames and per-move fuel exactly.

On 110 historical practice and confirmation worker requests, sharing repeated grid rows and compacting JSON reduced the snapshot payload from 377,940 to 287,145 characters. All 110 decoded to the original requests. Four of round 35’s eight live worker requests had exact request-hash matches among recent draws using the older encoding. They used 39,571 billed input tokens in total, down 4.8% from the sum of their historical medians, 41,563. This includes the provider’s input overhead.

In round 35 the trainer tried three times to retrieve a prior six-outcome probe saved with a training note. Only measured notes retained the result at that point. Replaying its exact request in an isolated store took four SDK resets, 396 prefix steps and six branch steps, and reproduced the original trainer-visible outcomes. New notes keep these raw outcomes too. Reading them back used zero SDK or model calls.

Round 36 was the first to receive actual binding-level fuel costs. Articoder replaced two per-pixel Lisp filters in the `ar25` alignment calculation with the existing `in-region` operation. It confirmed the second clear in 30 moves using 248,553 instructions, down 49.6% from 492,843. Across six alternating replays per policy, median CPU through that clear fell from 0.244 to 0.177 seconds. On the full 256-move confirmation episode, the new policy spent 4,113,965 checked instructions and the parent spent 6,874,313. Neither hired a worker.

Round 37 combined selected policy source with a practice experiment in eleven requests. Its confirmed `ft09` edit rejected nonmatching clue pixels earlier inside `direct`. It won all six levels in 75 moves using 3,378,331 instructions, down 4.9% from 3,551,899. Median CPU over six alternating replays per policy fell from 0.968 to 0.919 seconds. The other four confirmation games retained their levels, move costs and instruction counts.

An offline trial shortened the `ar25` practice probe’s 101-move route to the third clear to 79 moves by removing groups of actions and verifying that the level still cleared. The first 31 moves were fixed. This took 249 SDK resets, 8,079 prefix and verification steps and 12,680 trial steps. It establishes a shorter public route. The deployed policy still cleared two levels.

Replaying the round 8 `vc33` edit from four practice positions and the round 25 `ar25` edit from four more showed how a local policy-edit trial can distinguish candidates. Within twelve moves, the edited harness reached one more level than its parent at seven of those eight positions. All runs started with empty memory and zero workers. Submitting the exact `vc33` child from its saved local trial then reproduced its five-game training and confirmation promotion in an isolated store. All 20 official-SDK trials verified.

In round 38, Articoder used connected-component measurements to find and independently verify a 71-move practice path to the third level of `ar25`, shortening its previous 101-move path. Its candidate policy also reached the third clear on move 71 with 1,948,686 instructions. It exhausted the eight-million-instruction allowance after move 176. The complete episode failed verification and the incumbent stayed deployed.

A round-local cache now retains public frames reproduced by ordinary practice inspections. Replaying 101 historical inspection requests in their original round order produced identical results while reducing SDK resets from 101 to 23 and prefix steps from 8,415 to 1,790. Policy decisions, branching experiments, scored trials and held-out evaluation continue to use fresh SDK sessions.

In round 39, Articoder repaired its round 38 candidate on its first trainer call by checking remaining fuel before returning the next move. The promoted policy reached the third clear on move 71 in both training and fresh confirmation, then ended its confirmation episode successfully after 165 moves. The per-game confirmation level counts were `ar25` 3, `bp35` 1, `ft09` 6, `ls20` 1 and `vc33` 2.

The new planner derives a route from component sizes, positions and symmetries. Its object selection also uses literal color IDs. Starting both policies from the same reproduced practice position after move 30 with fresh memory and zero workers, the new policy reached the third clear 41 moves later. Its parent stayed at two levels throughout the 64-move window. Swapping colors 12 and 13 preserved the new policy's moves. Separately swapping color 5, 10 or 11 with 12, or reflecting the board and controls horizontally, kept it at two levels. These are controlled variants of one practice position. The new independent held-out draw cleared zero levels in 122 moves on `dc22` and zero in 128 on `tr87`.

## Training costs by round

Through round 39, training charged 30,000,416 input tokens and 565,754 output tokens. The journal and worker usage receipts cover 755 trainer calls and 505 worker calls. Each round had 1,000,000 input and 100,000 output tokens to share. The totals include estimated charges for a timed-out trainer call in round 2 and two failed worker calls in round 39. Worker calls count fresh model requests with usage receipts. Reused replies and requests denied before calling the model cost no additional tokens.

| Round | Trainer calls | Worker calls | Input tokens | Output tokens | Trials | Trial SDK steps | Promoted levels in confirmation |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 18 | 7 | 967,495 | 12,527 | 30 | 9,120 | — |
| 2 | 16 | 12 | 956,610 | 19,416 | 30 | 10,206 | — |
| 3 | 20 | 8 | 996,792 | 15,886 | 20 | 6,491 | — |
| 4 | 1 | 18 | 229,514 | 10,254 | 20 | 6,624 | 12/37 |
| 5 | 2 | 18 | 307,862 | 11,074 | 20 | 6,596 | 12/37 |
| 6 | 7 | 17 | 556,853 | 12,894 | 25 | 7,582 | 11/37 |
| 7 | 19 | 18 | 892,262 | 15,907 | 20 | 6,580 | 12/37 |
| 8 | 21 | 25 | 991,979 | 23,770 | 25 | 7,303 | 12/37 |
| 9 | 1 | 16 | 212,551 | 9,842 | 20 | 6,064 | 12/37 |
| 10 | 22 | 8 | 956,785 | 13,603 | 10 | 3,036 | — |
| 11 | 4 | 17 | 330,632 | 12,181 | 20 | 6,400 | 12/37 |
| 12 | 11 | 17 | 600,890 | 14,375 | 30 | 10,172 | 12/37 |
| 13 | 1 | 17 | 219,207 | 9,265 | 20 | 6,400 | 12/37 |
| 14 | 24 | 9 | 968,262 | 15,166 | 10 | 3,592 | — |
| 15 | 7 | 16 | 408,995 | 11,908 | 20 | 6,072 | 12/37 |
| 16 | 6 | 17 | 390,906 | 13,322 | 20 | 6,392 | 12/37 |
| 17 | 24 | 8 | 972,975 | 14,349 | 10 | 3,036 | — |
| 18 | 26 | 8 | 993,968 | 14,448 | 5 | 1,514 | — |
| 19 | 22 | 14 | 976,135 | 17,795 | 5 | 1,682 | — |
| 20 | 25 | 8 | 991,194 | 16,537 | 5 | 1,514 | — |
| 21 | 1 | 19 | 245,863 | 11,810 | 20 | 7,600 | 12/37 |
| 22 | 24 | 8 | 972,239 | 15,440 | 5 | 1,514 | — |
| 23 | 29 | 12 | 995,515 | 17,913 | 20 | 6,728 | 12/37 |
| 24 | 31 | 8 | 975,060 | 14,480 | 5 | 1,518 | — |
| 25 | 9 | 19 | 471,955 | 13,469 | 20 | 6,070 | 12/37 |
| 26 | 26 | 16 | 925,450 | 16,605 | 20 | 6,084 | 12/37 |
| 27 | 30 | 8 | 985,443 | 11,382 | 5 | 1,521 | — |
| 28 | 27 | 7 | 980,502 | 12,818 | 5 | 1,353 | — |
| 29 (interrupted) | 12 | 8 | 451,160 | 8,164 | 5 | 1,521 | — |
| 30 | 39 | 8 | 984,324 | 15,118 | 5 | 1,521 | — |
| 31 | 37 | 7 | 991,921 | 11,221 | 5 | 1,357 | — |
| 32 | 34 | 7 | 986,261 | 10,908 | 5 | 1,353 | — |
| 33 | 30 | 13 | 989,223 | 14,476 | 25 | 6,777 | 12/37 |
| 34 | 29 | 14 | 964,018 | 13,392 | 25 | 7,208 | 12/37 |
| 35 | 33 | 8 | 907,167 | 10,322 | 5 | 1,521 | — |
| 36 | 29 | 11 | 991,663 | 15,060 | 20 | 5,412 | 12/37 |
| 37 | 29 | 14 | 953,948 | 18,122 | 25 | 6,777 | 12/37 |
| 38 | 28 | 14 | 970,892 | 24,095 | 10 | 3,071 | — |
| 39 | 1 | 26 | 335,945 | 26,440 | 20 | 6,154 | 13/37 |

Trial SDK steps include live moves, probe moves, replayed prefixes and independent verification. For rounds 1–7 the total combines recorded moves and probes with the replay lengths of verified episodes. From round 8 the runner counts the SDK operations directly. Training diagnostics and held-out evaluations have separate receipts. A dash indicates that the round retained its incumbent.

Round 40 stopped before completing a comparison. Its journal retained 24 returned trainer calls, and ten committed training trials accounted for 14 worker calls with usage. These records cover 804,295 input tokens, 17,877 output tokens and 3,542 trial SDK steps. One additional worker assignment lacked a usage receipt. The interrupted round produced no final budget report. Its two five-game practice draws both cleared 13 levels and neither changed the deployment. These partial counts are additional to the table.

The eight-hour window began at 08:26:42 UTC on December 8. Training stopped at 16:37:25 UTC, 10 minutes and 43 seconds after the planned cutoff. The supervisor used a process timeout that did not track the full wall-clock interval across host suspension. The local supervisor now checks the wall clock between short process waits.

The 21 external evaluations used separate allowances totaling 2,630,370 charged input and 250,100 charged output tokens. Their 42 independently replayed games took 5,251 live moves.

The 1,260 journaled trainer calls and worker calls with usage receipts averaged 4.21 per minute of training-process wall time, including model waits. Rounds 9–25 also counted 29,365 checked policy requests such as moves, probes and delegations, averaging 5.05 per second. The trainer made another 315 requests to propose, evaluate or promote in that period.

Round 29 stopped when an external replay study held a database read lock during a trainer write. Its row comes from the model journal and five committed trial receipts. The trainer journal retained the final response, but the corresponding proposal and inspection did not commit. Training resumed from `c5d7ee82` with write-ahead logging.

The five-game replay benchmark also tested concurrent scheduling with an artificial 1.5-second delay for each of its nine recorded worker replies. Across two runs per setting, median elapsed time fell from 20.61 seconds with one game at a time to 12.33 seconds with five concurrent games. Complete game receipts, including moves, worker requests, frames and fuel, matched. On live runs, the first round with concurrent games reached its first trainer request in 97.9 seconds. The previous three rounds took 132.8–144.5 seconds with fresh model replies.

## The second level of `vc33`

In round 8, revision `04594638` cleared the second level of `vc33` on move 10 in both training and fresh confirmation. Its parent cleared one level on the training draw and reached the second level on move 47 in confirmation. Both policies used the same limits. All four other confirmation games retained their previous wins and levels.

| Cost to the second `vc33` clear on the confirmation draw | Parent `ca092e6a` | New policy `04594638` |
| --- | ---: | ---: |
| Live moves | 47 | 10 |
| Worker calls before the clear | 5 | 0 |
| SDK steps for probes, including replayed prefixes | 38 | 58 |
| Total SDK steps, including independent verification | 132 | 78 |
| SDK resets | 12 | 12 |
| Checked instructions | 215,275 | 47,605 |

The costs above come from stopping each policy at its confirmed second clear and reproducing every move, frame hash and instruction count up to that point. Six SDK seeds produced the same starting layout and identical ten-move trace for the new policy. The independent held-out evaluation of this revision cleared 0 of 6 levels in `dc22` and 0 of 6 in `tr87`.

## Engine timing

The published benchmark runs the same older policy, nine recorded worker replies and the official offline SDK on both engines. All 568 live moves, 535 probe SDK steps, per-move fuel counts and frame hashes matched. Four runs per engine alternated execution order on the same machine.

| Paired measurement | Engine commit | Median process CPU | Median elapsed time |
| --- | --- | ---: | ---: |
| First comparison | `ce5b077` | 16.53 s | 16.54 s |
| First comparison | `5cbc335` | 8.22 s | 8.22 s |
| After round 17 | `ce5b077` | 14.23 s | 14.24 s |
| After round 17 | `fbcb1af` | 5.57 s | 5.58 s |

These timings include independent SDK verification. They exclude live model latency and initial policy compilation. [Run the five-game benchmark](arc-agi-3-practice.md#reproduce-engine-timings).

The second paired measurement ran the frozen workload 2.55 times as fast as the starting engine. The frame encoder reproduced all 1,677 hashes in a separate replay. The memory checker matched the previous implementation’s return values and error messages on 66,484 combinations of values, size budgets and depth limits.

Loading the round 7 parent from the revision store and applying its actual promoted edit took 7.29 s of CPU before the reader changes and 1.59 s afterward, measured over three runs per version. Both produced revision `ca092e6a`. A separate comparison checked reader acceptance, parsed forms, and source positions at 271,823 syntax nodes.

## Training cost

The first eight rounds used 5,899,367 input and 121,728 output tokens in total. Each round received its own 1,000,000 input and 100,000 output allowance. Held-out evaluation used a separate allowance for each deployed revision.

Round 8 ran for 11 minutes 17 seconds. It used 21 trainer calls and 25 worker calls, totaling 991,979 input and 23,770 output tokens. Its 25 training and confirmation trials used 7,303 SDK steps and 205 resets. Learner-requested inspections used another 1,113 steps and 39 resets. Identical worker replies reused across paired trials incurred no additional model call.

## Sensitivity to display colors

As an external diagnostic on the five training games, `04594638` played up to 128 moves per game with 16 probe moves and zero workers. It cleared 12 of 37 levels with the original colors. Two consistent color permutations each reduced the result to 1 of 37. All 15 trials passed independent replay. The permutations kept color 0 and shuffled colors 1 through 15 with Python random seeds 3817 and 9101. This diagnostic measures the local policy's dependence on display colors. The official held-out scores above include its workers.

The same 128-move, worker-free test on `257fd761` cleared 12 levels with original colors. Swapping the two most common nonzero colors in each game's initial frame reduced the result to 3 levels. Swapping the two rarest nonzero colors reduced it to 2, and the seed-3817 shuffle produced 1. All 20 episodes passed independent replay. The training CLI now supplies the common-color comparison to the learner for each incumbent and tracks its SDK cost separately.

## What a worker changed

On the round 12 `ar25` confirmation draw, one recorded worker brought the second clear forward from move 38 to move 31. The complete episode used 749 SDK steps with that worker and 588 with zero workers. On `bp35`, one worker brought the confirmation clear forward from move 39 to move 31, while a different training draw reached it on move 39 with or without workers. On `vc33`, the second clear came on move 10 at every tested worker allowance. All six hires in the unrestricted draw came after that clear.

These comparisons replayed both recorded draws per game at worker limits 0, 1, 2, 4 and 32. All 50 runs passed independent SDK verification. Every requested worker program matched its recorded request, so the study made zero new model calls.

With the round 26 policy, ten recorded `bp35` and `vc33` episodes yielded 44 verified comparisons at different worker limits, all without new model calls. On one of five `bp35` draws a single worker advanced the first clear from move 39 to move 29. The other four draws cleared on move 39 with or without workers. All five `vc33` draws cleared two levels by move 10 with or without workers. Each unrestricted draw hired six workers after that second clear, and each of the three freshly charged sets of six used 56,911–57,605 input tokens.
