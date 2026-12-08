# ARC efficiency experiment

## Results through training round 8

On December 8, 2026, Articoder evolved five confirmed policies from the starting revision `4b3ab785`. The most recent, `04594638`, cleared the second level of `vc33` on move 10 in both training and fresh confirmation. Its parent cleared one level on the training draw and reached the second level on move 47 in confirmation. Both policies used the same limits. All four other confirmation games retained their previous wins and levels.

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

| Engine commit | Median process CPU | Median elapsed time |
| --- | ---: | ---: |
| `ce5b077` | 16.53 s | 16.54 s |
| `5cbc335` | 8.22 s | 8.22 s |

These timings include independent SDK verification. They exclude live model latency and initial policy compilation. [Run the five-game benchmark](arc-agi-3-practice.md#reproduce-engine-timings).

Loading the round 7 parent from the revision store and applying its actual promoted edit took 7.29 s of CPU before the reader changes and 1.59 s afterward, measured over three runs per version. Both produced revision `ca092e6a`. A separate comparison checked reader acceptance, parsed forms, and source positions at 271,823 syntax nodes.

## Training cost

The first eight rounds used 5,899,367 input and 121,728 output tokens in total. Each round received its own 1,000,000 input and 100,000 output allowance. Held-out evaluation used a separate allowance for each deployed revision.

Round 8 ran for 11 minutes 17 seconds. It used 21 trainer calls and 25 worker calls, totaling 991,979 input and 23,770 output tokens. Its 25 training and confirmation trials used 7,303 SDK steps and 205 resets. Learner-requested inspections used another 1,113 steps and 39 resets. Identical worker replies reused across paired trials incurred no additional model call.

## Sensitivity to display colors

As an external diagnostic on the five training games, `04594638` played up to 128 moves per game with 16 probe moves and zero workers. It cleared 12 of 37 levels with the original colors. Two consistent color permutations each reduced the result to 1 of 37. All 15 trials passed independent replay. The permutations kept color 0 and shuffled colors 1 through 15 with Python random seeds 3817 and 9101. This diagnostic measures the local policy's dependence on display colors. The official held-out scores above include its workers.
