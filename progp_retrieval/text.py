"""Small exact text index with a sparse, two-sided embedding learned from selections."""
from collections import Counter
from dataclasses import dataclass
from functools import lru_cache
import math
import re

from . import Program, Query, Service, compile_program


@dataclass(frozen=True)
class Judgment:
    context: str
    prompt: str
    ids: tuple

    @classmethod
    def ask(cls, reference, dataset, context, prompt, k=5):
        hits = reference(dataset,context,prompt,k)
        return cls(context,prompt,tuple(hit['id'] for hit in hits))


def _encode(text):
    return Counter(re.findall(r'\w+',text.casefold()))


def _unit(values):
    if not isinstance(values,dict):
        values = dict(enumerate(values))
    norm = math.sqrt(sum(float(x)**2 for x in values.values()))
    if not math.isfinite(norm):
        raise ValueError('Nonfinite embedding')
    return {k:float(v)/norm for k,v in values.items() if v} if norm else {}


def _dot(a,b):
    if len(a)>len(b):
        a,b=b,a
    return sum(v*b.get(k,0.) for k,v in a.items())


class TextIndex:
    """Immutable snapshot. Cache item vectors once, including across candidate comparisons."""
    def __init__(self, records, encode=_encode):
        self._encode = lru_cache(maxsize=128)(lambda s: _unit(encode(s)) if s else {})
        self._docs = {}
        for row in records:
            key, text = row['id'],row['text']
            if type(key) not in (str,int) or key in self._docs or type(text) is not str:
                raise ValueError("Expected unique integer or string IDs and text")
            if not text.strip() or len(text)>2048 or (type(key) is str and len(key)>128):
                raise ValueError("Expected bounded records")
            self._docs[key] = text,self._encode(text)
        # Each snapshot owns its route, even when two datasets use the same IDs.
        self._route = ('reference',(3,2,0),(),{})
        self._fitted = frozenset()

    def _features(self, q):
        return self._encode(q.prompt),self._encode(q.context)

    def _fit(self, cases):
        # One query dimension per demonstration. The aligned message key is a
        # sparse vector of reciprocal teacher ranks. Unseen rows retain base recall.
        examples, keys = [],{}
        for j,(q,ids) in enumerate(cases):
            examples.append(self._features(q))
            for rank,key in enumerate(ids,1):
                keys.setdefault(key,{})[j] = 1./rank
        return 'learned',(3,2,8),tuple(examples),keys

    def candidates(self, q):
        name,(a,b,m),examples,keys = self._route
        prompt,context = self._features(q)
        if not context:
            a,b = a+b,0
        probe = {}
        for j,(p,c) in enumerate(examples):
            sim = _dot(prompt,p)
            if context or c:
                sim = .5*(sim+_dot(context,c))
            if sim>0:
                probe[j] = sim**2
        rows = []
        for key,(text,v) in self._docs.items():
            rows.append([dict(id=key,text=text),_dot(prompt,v),_dot(context,v),_dot(probe,keys.get(key,{}))])
        # Bound both the VM reply and fuel. Preserve original input order for ties.
        if len(rows)>32:
            indices = sorted(range(len(rows)),key=lambda i:
                a*rows[i][1]+b*rows[i][2]+m*rows[i][3],reverse=True)[:32]
            rows = [rows[i] for i in sorted(indices)]
        return dict(route=name,rows=rows,prompt=a,context=b,learned=m)

    def optimize(self, training, holdout, *, activate=False):
        """Fit privately, select on training, validate once, optionally swap this in-memory route."""
        return self._optimize(training,holdout,activate,False)

    def _optimize(self, training, holdout, activate, exact):
        from copy import copy
        seen = set()
        def validate(samples):
            cases = []
            for sample in samples:
                q = Query.make(sample.context,sample.prompt,1)
                identity = tuple(' '.join(t.casefold().split()) for t in (q.prompt,q.context))
                if identity in seen:
                    raise ValueError("Duplicate training or holdout situation")
                seen.add(identity)
                ids = tuple(sample.ids)
                if (not ids or len(ids)!=len(set(ids)) or
                        any(type(i) not in (str,int) or i not in self._docs for i in ids)):
                    raise ValueError("Need nonempty judgments from this dataset")
                cases.append((q,ids))
            if not cases:
                raise ValueError("Need both training and holdout judgments")
            return cases
        train = validate(training)
        fitted = frozenset(seen)
        seen.update(self._fitted)
        test = validate(holdout)
        baseline = self._route
        alternatives = [('reference',(3,2,0),(),{}),('prompt',(1,0,0),(),{}),
                        ('context',(1,4,0),(),{}),self._fit(train)]
        routes = [baseline]+[r for r in alternatives if r!=baseline]
        sandbox = copy(self)
        retrieve = Service({'test':sandbox}).binding()
        def correct(i,cases):
            sandbox._route = routes[i]
            successes = []
            for n,(q,ids) in enumerate(cases):
                hits = retrieve('test',q.context,q.prompt,1)
                if hits and hits[0]['id']==ids[0]:
                    successes.append(n)
            return successes
        trials = [dict(index=i,route=r[0],correct=len(correct(i,train))) for i,r in enumerate(routes)]
        winner = compile_program('select-retriever')(trials)['index']
        before,after = correct(0,test),correct(winner,test)
        accepted = compile_program('accept-retriever')(before,after,len(test) if exact else None)
        if activate and accepted:
            self._route = routes[winner]
            self._fitted = self._fitted | fitted
        return dict(trials=trials,selected=routes[winner][0],holdout=len(test),
                    before=len(before),after=len(after),accepted=accepted,
                    activated=bool(activate and accepted),active=self._route[0])


class Adaptive:
    """Start with a dataset's expert. Only lower the operation actually measured."""
    def __init__(self, records, expert, encode=_encode):
        self._index = TextIndex(records,encode)
        self._expert = Program(expert)
        self._fast = None

    def candidates(self,q):
        if q.limit==1 and self._fast is not None:
            page = self._fast.candidates(q)
            if any(self._matches(page,row) for row in page['rows']):
                return page
        return self._expert.candidates(q)

    @staticmethod
    def _matches(page,row):
        return page['prompt']*row[1]+page['context']*row[2]+page['learned']*row[3] > 0

    def optimize(self, training, holdout, *, activate=False):
        """Collect expert labels offline. Require exact top-one agreement on every holdout."""
        from copy import copy
        reference = Service({'expert':self._expert}).binding()
        def label(cases):
            out=[]
            for context,prompt in cases:
                hits = reference('expert',context,prompt,1)
                if not hits:
                    raise ValueError("An abstention cannot certify a replacement")
                hit, = hits
                if (set(hit)!={'id','text'} or hit['id'] not in self._index._docs or
                        hit['text']!=self._index._docs[hit['id']][0]):
                    raise ValueError("Expert selection differs from the indexed snapshot")
                out.append(Judgment(context,prompt,(hit['id'],)))
            return out
        candidate = copy(self._fast or self._index)
        report = candidate._optimize(label(training),label(holdout),True,True)
        # If the reference heuristic already agrees, it also qualifies as a fast route.
        exact = report['accepted']
        if activate and exact:
            self._fast = candidate
        report.update(accepted=exact,activated=bool(activate and exact),
                      active=self._fast._route[0] if self._fast else 'program')
        return report
