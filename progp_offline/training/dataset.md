# ProGP offline training data

This is a private UTF-8 JSONL export. Each line is a complete record. Read it as data. Do not execute the supplied programs automatically. The files are independent of any tokenization scheme or hardware. No model weights are included.

## Using the files

| File | One record represents | Suggested use |
| --- | --- | --- |
| `sft.jsonl` | A unique passing assistant response in a three-message chat | Apply the student model's chat template and train on assistant tokens only. |
| `rl.jsonl` | An observed prompt, completion, Boolean label and binary reward | Offline reward modeling or binary feedback. A reward of 1 means the answer passed the recorded checks. A reward of 0 means it failed. |
| `preferences.jsonl` | A common prompt with chosen and rejected assistant messages | Pairwise preference training. Both sides saw identical instructions and input and used the same evaluation contract. |
| `flags.jsonl` | One real API turn, including repeated answers and turns awaiting review | Join to the full local trace by session, turn, run head and event IDs. `sft_line` and `rl_line` are one-based. |
| `searches.jsonl` | One parallel search, including the ordered branch records, selection rule, ranking and winner | Study search behavior separately from answer quality. |
| `manifest.json` | Run heads, verified event counts, journal digests, file counts and SHA-256 checksums | Check file integrity and trace origin. |

Only the original system instructions and user input appear in the prompt. The assistant message contains the visible response, including its original formatting. Later diagnostics, held-out cases and rankings stay outside the prompt. Review sensitive material before sharing. Even ordinary program inputs can contain private observations.

## Interpreting scores

`label-turn.arti` is the grading policy used by this export. An answer is graded within its own attempt. The next model request closes that attempt. A later fix cannot erase an earlier failure. A passing branch that lost a tie remains good. An incomplete branch stays in the search record and contributes no training example. Advice, missing evidence and ambiguous checks receive `review` and no reward. A simulator pass provides no hardware assurance.

Use `sample_id` to join repeated observations to one training row. `prompt_id` hashes the student-visible prompt. `match_id` also accounts for the task, language, role and evaluation context. A change of instructions breaks a preference match. `group_id` ties related trials together. Keep each group and each search in one split, including retries. The files contain overlapping views of the same examples, so avoid randomly splitting individual lines or combining all three training files as independent samples.

These are small, recorded off-policy examples. There are no behavior log probabilities, online rollouts, or independent benchmark splits. Validate the conversion on the target trainer before expanding the corpus. Keep the raw run directories separately for future regrading and additional metadata.
