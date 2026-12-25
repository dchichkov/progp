"""Optional NumPy backend for shared, precomputed multi-channel retrieval."""
from dataclasses import dataclass
import numpy as np


class Projection:
    """Multi-output ridge projection. Input and output axes are host-defined."""
    def __init__(self, groups, config, encode):
        self.floor = config["floor"]
        ridge = config["ridge"]
        x, y = [], []
        for col, group in enumerate(groups):
            if not isinstance(group, list) or not group:
                raise ValueError("Need examples for every intent")
            for example in group:
                if not isinstance(example,str) or not example.strip():
                    raise ValueError("Expected nonempty example strings")
                x.append(encode(example))
                y.append(col)
        x = np.stack(x).astype(np.float64)
        self.center = x.mean(axis=0)
        x -= self.center
        labels = np.eye(len(groups))[y]
        labels -= labels.mean(axis=0)
        if len(x) < x.shape[1]:
            w = x.T @ np.linalg.solve(x @ x.T + ridge * np.eye(len(x)),labels)
        else:
            w = np.linalg.solve(x.T @ x + ridge * np.eye(x.shape[1]),x.T @ labels)
        self.center = self.center.astype('f')
        self.matrix = w.astype('f')

    def __call__(self, semantic):
        scores = (semantic-self.center) @ self.matrix
        return (scores / max(self.floor,float(np.linalg.norm(scores)))).astype('<f4')


@dataclass
class Batch:
    """Aligned numeric channels over an immutable scoped view. Higher ID breaks ties."""
    ids: np.ndarray
    groups: list
    channels: dict
    weights: dict
    render: object
    eligible: object = None


def _cut(ids, scores, indices, k):
    """Exact, unordered top k. Keep newest row at a tied partition boundary."""
    if len(indices)<=k:
        return indices
    values = scores[indices]
    cutoff = np.partition(values,-k)[-k]
    keep = values>cutoff
    ties = np.flatnonzero(values==cutoff)
    n = k-int(keep.sum())
    keep[ties[np.argpartition(ids[indices[ties]],-n)[-n:]]] = True
    return indices[keep]


class Indexed:
    """Provide features for the service, never a list of already ranked answers."""
    def __init__(self, features, rerank=None, depth=10):
        if type(depth) is not int or not 1<=depth<=100:
            raise ValueError('Expected a reranking depth from 1 to 100')
        self.features = features
        self.rerank = rerank
        self.depth = depth

    def candidates(self, q):
        batch = self.features(q)
        ids = batch.ids
        if (not batch.channels or ids.ndim!=1 or ids.dtype.kind not in 'iu'
                or len(batch.groups)!=len(ids)
                or any(v.shape!=ids.shape for v in batch.channels.values())
                or (batch.eligible is not None and batch.eligible.shape!=ids.shape)):
            raise ValueError('Expected aligned features')
        scores = sum(batch.weights[name]*v for name,v in batch.channels.items())
        if scores.shape!=ids.shape or not np.isfinite(scores).all():
            raise ValueError('Invalid scores')
        eligible = np.arange(len(ids)) if batch.eligible is None else np.flatnonzero(batch.eligible)
        # Keep the transfer bounded, even if a long event fills multiple pages.
        # Widen the cut until k distinct groups are represented, without discarding
        # lower-scoring documents merely because a group has many observations.
        n = min(len(eligible),max(q.limit,self.depth if self.rerank else 0))
        count = n
        while True:
            indices = _cut(ids,scores,eligible,count)
            winners = {}
            for i in indices:
                key = batch.groups[i]
                if key is None:
                    key = ('id',int(ids[i]))
                old = winners.get(key)
                if old is None or (scores[i],ids[i])>(scores[old],ids[old]):
                    winners[key] = i
            if len(winners)>=n or count==len(eligible):
                break
            count = min(len(eligible),count*2)
        chosen = _cut(ids,scores,np.array(list(winners.values()),dtype=int),n)
        records = [batch.render(int(i),float(scores[i])) for i in chosen]
        values = scores[chosen]
        if self.rerank and records:
            values = np.asarray(self.rerank(q,records),dtype=float)
            if values.shape!=chosen.shape or not np.isfinite(values).all():
                raise ValueError('Reranker must return one finite score per item')
            for hit,value in zip(records,values):
                hit['retrieval_score'] = hit['score']
                hit['score'] = round(float(value),5)
        rows, docs = [], {}
        for i,hit,value in zip(chosen,records,values):
            key = int(ids[i])
            if hit.get('id')!=key or not isinstance(hit.get('text'),str) or str(key) in docs:
                raise ValueError('Mismatched indexed record')
            rows.append([key,float(value),batch.groups[i]])
            docs[str(key)] = hit
        return dict(route='indexed',rows=rows,docs=docs)
