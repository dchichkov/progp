# ARC efficiency experiment

## Results through training round 17

Articoder promoted eleven revisions over seventeen rounds. The latest, `257fd761`, won one of five practice games and cleared 12 of 37 levels in fresh confirmation. Every deployed revision and the starting policy cleared 0 of 12 levels on the two held-out games. All 24 held-out game trials passed independent replay.

In round 11, Articoder revised the maze tile classifier. On `ls20` it reached the same confirmed level on move 13 using 390,710 instructions, down from 433,397. In round 12 it used `in-region` to detect changes in the playfield. Its five confirmation games used 5,307,620 instructions in total through their respective last clears, compared with 5,314,278 for the parent.

In round 13, the policy reached the second `vc33` clear in ten moves using 31,111 checked instructions, down from 45,995 on the same fresh confirmation draw. Round 15 reduced the cost of completing all six `ft09` levels in 75 moves from 3,988,736 to 3,833,064 instructions. Round 16 changed how the policy scans five-by-five tiles and reached the first `ls20` clear on move 13 using 300,699 instructions, down from 390,566.

### Training costs by round

The first seventeen rounds charged 10,960,570 input tokens and 235,739 output tokens across 204 trainer calls and 248 worker calls. Each round had 1,000,000 input and 100,000 output tokens to share. One timed-out trainer call in round 2 used an estimated charge. Worker calls count fresh model requests with usage receipts. Reused replies and requests denied before calling the model cost no additional tokens.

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

Trial SDK steps include live moves, probe moves, replayed prefixes and independent verification. For rounds 1–7 the total combines recorded moves and probes with the replay lengths of verified episodes. From round 8 the runner counts the SDK operations directly. Training diagnostics and held-out evaluations have separate receipts. A dash indicates that the round retained its incumbent.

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

## What a worker changed

On the round 12 `ar25` confirmation draw, one recorded worker brought the second clear forward from move 38 to move 31. The complete episode used 749 SDK steps with that worker and 588 with zero workers. On `bp35`, one worker brought the confirmation clear forward from move 39 to move 31, while a different training draw reached it on move 39 with or without workers. On `vc33`, the second clear came on move 10 at every tested worker allowance. All six hires in the unrestricted draw came after that clear.

These comparisons replayed both recorded draws per game at worker limits 0, 1, 2, 4 and 32. All 50 runs passed independent SDK verification. Every requested worker program matched its recorded request, so the study made zero new model calls.
