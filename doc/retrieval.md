# Prompt-guided retrieval

An Arti program asks for the best records in a named dataset, given its situation and a retrieval goal.

~~~lisp
(retrieve "manuals" "the server is offline" "find the restart procedure" 3)
~~~

The arguments are dataset, context, prompt and result limit. A query can include a string, a small JSON object or list as context, or None. Limits range from 1 to 16. The answer is an ordered list of records with id and text. An empty result is valid. IDs are scoped to one dataset. The host grants names explicitly. A dataset name does not grant file, network or interpreter access.

## Choose a dataset

| What you have | What to grant | What gets cached |
| --- | --- | --- |
| An existing tool or search program | `Program(lookup)` | The host chooses |
| A collection of text records | `TextIndex(records, encode)` | Encoded records and recent queries |
| A program that can label a text collection | `Adaptive(records, expert)` | Record vectors and learned scores from demonstrations |
| Stored embeddings or several scoring channels | `Indexed(features, rerank)` | Host-managed vectors, with optional reranking of a shortlist |

Run the Python examples from the repository root after [installing Hy](getting-started.md#installation). The first two examples require only the standard progp environment. The numeric example also needs NumPy.

## Start with a program

The [checked retrieval program](../progp_retrieval/retrieve.arti) works with an existing expert, a plain collection or an optimized route. The public call stays the same. A host can provide a function that searches a database, runs a progp investigation, or combines tools. Its output must be bounded and contain unique IDs. Keep the dataset snapshot and allowed tools fixed for the duration of an investigation.

~~~python
import hy
from prog_library import library
from progp_retrieval import Service, TextIndex

manuals = TextIndex([
    {"id": "lan", "text": "Restart procedure for the network switch"},
    {"id": "dns", "text": "Check resolver configuration"},
])
service = Service({"manuals": manuals})
retrieve = library("retrieve", {"request": service.request})
print(retrieve("manuals", "network", "restart procedure", 2))
~~~

Use service.binding() to obtain the same checked closure from a pinned host. Give it to a caller as a lexical binding named retrieve. For a resumable process, launch library("retrieve") without capabilities. It suspends on retrieval.candidates. Reply to that specific request ID with service.request(name, *args). Tests cover both forms.

TextIndex precomputes and normalizes each item vector. Its default encoder produces sparse token counts. An optional encode function can return dense embeddings or a numeric feature dictionary. The query and context are encoded separately. A bounded list of up to 32 candidates goes to Arti for weighted ranking. Equal scores retain input order. For large datasets implement a candidates(query) adapter or expose an existing ordered search through Program(lookup). The generic rank-page program handles successive pages of scored, grouped results.

## Learn from an expert on idle compute

Adaptive starts with a trusted expert that returns records from an immutable text collection. The example below runs entirely locally. The expert uses a second progp lookup as its search tool.

~~~python
from progp_retrieval import Adaptive, Service, TextIndex

records = [{"id": "a", "text": "capacity handbook"},
           {"id": "b", "text": "connectivity manual"}]
search = Service({"reference": TextIndex(records)}).binding()

def expert(query):
    term = "capacity" if "full" in query.context else "connectivity"
    return search("reference", "", term, query.limit)

index = Adaptive(records, expert)
retrieve = Service({"manuals": index}).binding()
print(retrieve("manuals", "full", "which remedy", 1))
report = index.optimize(
    [("full", "which remedy"), ("offline", "which remedy")],
    [("full volume", "which remedy"), ("offline again", "which remedy")],
    activate=True,
)
print(report)
print(retrieve("manuals", "offline today", "which remedy", 1))
~~~

The study queries the expert for each supplied situation. It compares the incumbent, fixed prompt and context weights, and a sparse learned projection. Each demonstration supplies an embedding dimension. An item key stores its reciprocal rank across demonstrations. The query vector measures similarity to their prompt and context pairs. Their dot product contributes a separate reranking score. The projection grows with the examples and is intended for small studies. Base document embeddings stay cached.

[Selection](../progp_retrieval/select-retriever.arti) uses training results only. The [acceptance rule](../progp_retrieval/accept-retriever.arti) requires the proposed fast path to reproduce the expert's first choice on every held-out case. The default run reports without activating. Activation only changes this in-memory instance. Requests for multiple records or with no positive fast match still use the expert. An expert abstention or an out-of-snapshot label stops the trial. A scheduled run can spend model calls if its host supplies a remote expert. This package starts no scheduler or external provider.

For previously reviewed labels use TextIndex.optimize with lists of Judgment(context, prompt, ids). Judgment.ask can collect an ordered label from another retrieval binding. Replacing a fast route requires additional correct held-out top choices with no lost successes. Provide fresh disjoint cases, including different sessions. The service rejects exact normalized duplicates. It cannot detect paraphrases or confirm factual correctness. This gate measures top-one agreement. Larger evaluations should measure latency, cost, abstention quality, and recall at the required depth.

Run the offline checks with Python 3.12 and Hy installed.

~~~sh
python -B test_retrieval.py
~~~

## Cached numeric channels

The optional [NumPy adapter](../progp_retrieval/vectors.py) handles collections with precomputed semantic, visual or task-specific vectors. Grant an Indexed(features) dataset. Its features(query) callback returns a Batch with aligned integer IDs, group IDs (None for ungrouped records), one score array per channel, scalar weights, a render(index, score) function and an optional eligibility mask. The host applies the grant before building the batch. Render returns an id, text and score with any allowed metadata.

The adapter selects an exact shortlist by weighted sum. It widens the cut to account for duplicate groups and prefers higher IDs on ties. Only selected records are rendered. A host may pass a rerank(query, records) callback. It receives up to max(k, depth) records, one per group, and returns one finite score per row. The old score survives as retrieval_score. The [Arti program](../progp_retrieval/retrieve.arti) orders the final records. The default depth is ten. Limit the number of pairs for a costly scorer and always recheck recall after changing the first retrieval stage.

Here the host projects each record once. A new context changes the query vector without changing the record matrix. The tiny hand-written vectors make the example deterministic. Replace the encoder with your model for a real dataset.

~~~python
import numpy as np
from progp_retrieval import Service
from progp_retrieval.vectors import Batch, Indexed

records = ["restart network", "restart database"]
ids = np.array([1, 2])

def encode(text):
    return np.array([word in text.split() for word in ("network", "database", "restart")], dtype=float)

vectors = np.stack([encode(text) for text in records])

def features(q):
    probe = encode(q.prompt) + 0.4 * encode(q.context)
    def render(i, score):
        return dict(id=int(ids[i]), text=records[i], score=score)
    return Batch(ids, [None, None], {"text": vectors @ probe}, {"text": 1.0}, render)

find = Service({"manuals": Indexed(features)}).binding()
assert find("manuals", "network", "restart", 1)[0]["id"] == 1
assert find("manuals", "database", "restart", 1)[0]["id"] == 2
~~~

## Local Qwen training

The [optional reranker](../progp_retrieval/qwen.py) uses a local copy of [Qwen3-Reranker-0.6B](https://huggingface.co/Qwen/Qwen3-Reranker-0.6B) with PyTorch, transformers and safetensors. Keep these dependencies in a separate environment. The service and the numeric route work without them. Use a private directory for training examples, model files and scores.

~~~sh
python -m progp_retrieval.qwen --model MODEL_DIR train lists.jsonl NEW_DIR --epochs 10
python -m progp_retrieval.qwen --model MODEL_DIR serve --adapter NEW_DIR/adapter.safetensors
~~~

Each JSON line of training data has a prompt, context string, split (train or test) and items, each with text and a nonnegative relevance label. Training optimizes a listwise loss on rank-eight adapters in the final twelve layers. Evaluation compares the initial order, frozen scorer and adapted scorer on fixed test lists. The resident scorer emits a ready object, then accepts one JSON object per line with prompt, context and docs (a list of strings). It emits scores in the same order. Use trusted local inputs and bound their sizes in the host.

A minimal `lists.jsonl` file for a smoke test contains one list in each split. Actual training needs many more judgments. Keep every held-out prompt and context pair out of the training split.

~~~jsonl
{"prompt":"reset a switch","context":"network","split":"train","items":[{"text":"restart switch","label":1},{"text":"back up database","label":0}]}
{"prompt":"restart a data store","context":"database","split":"test","items":[{"text":"inspect switch","label":0},{"text":"restart database","label":1}]}
~~~

For fast approximate retrieval, [Towers.fit](../progp_retrieval/distill.py) takes the training rows in scores.jsonl, an encoder and its version string. Supply equally sized candidate lists. Cache normalized document projections and apply the separate query projection when context changes. A model saved with Towers.save retains the encoder identity. Keep evaluation rows out of fitting, test the complete pipeline on new snapshots, and choose explicitly which models to serve. None of these commands promotes a model.
