"""Named, read-only retrieval capabilities. No implicit files, tools or model calls."""
from dataclasses import dataclass
import json
from pathlib import Path

HERE = Path(__file__).parent
PROGRAMS = ('retrieve', 'select-retriever', 'accept-retriever', 'rank-page')


def compile_program(name, extra=None):
    """Compile against a host's checked progp runtime, including a pinned installation."""
    import hy
    from prog_eval import compile_prog, read_prog
    from prog_library import data
    if name not in PROGRAMS:
        raise ValueError("Unknown retrieval program")
    caps = dict(data)
    caps.update(extra or {})
    if name == 'retrieve':
        caps['rank-page'] = compile_program('rank-page')
    if name == 'rank-page':
        caps['contains?'] = lambda xs,x: x in xs
    return compile_prog(read_prog((HERE/(name+'.arti')).read_text()),caps,fuel=65536)


@dataclass(frozen=True)
class Query:
    context: str
    prompt: str
    limit: int

    @classmethod
    def make(cls, context, prompt, limit, maximum=16):
        if context is None:
            context = ''
        if isinstance(context,(dict,list)):
            context = json.dumps(context,ensure_ascii=False,sort_keys=True,allow_nan=False)
        if type(context) is not str or len(context)>2048:
            raise ValueError("Expected bounded context")
        if type(prompt) is not str or not prompt.strip() or len(prompt)>2048:
            raise ValueError("Expected a bounded, nonempty retrieval prompt")
        if type(limit) is not int or not 1<=limit<=maximum:
            raise ValueError(f'Expected 1 to {maximum} results')
        return cls(context,prompt,limit)


class Program:
    """An expert, including an agent with search tools, bound to one dataset."""
    def __init__(self, lookup):
        self.lookup = lookup

    def candidates(self, q):
        hits = self.lookup(q)
        if not isinstance(hits,list) or len(hits)>q.limit:
            raise ValueError("Expected a bounded result list")
        seen = set()
        for hit in hits:
            if (type(hit) is not dict or type(hit.get('id')) not in (int,str)
                    or type(hit.get('text')) is not str or hit['id'] in seen):
                raise ValueError("Expected unique IDs and text")
            seen.add(hit['id'])
        # Validate data before returning it to a checked program.
        return dict(route='program',hits=json.loads(json.dumps(hits,allow_nan=False)))


class Service:
    """A lexical registry. Program code can name a grant, never open a path or install a route."""
    def __init__(self, datasets, *, maximum=16):
        if type(maximum) is not int or not 1<=maximum<=100:
            raise ValueError("Invalid result budget")
        self.maximum = maximum
        self._datasets = dict(datasets)
        if not all(type(key) is str and key for key in self._datasets):
            raise ValueError("Expected dataset names")

    def request(self, name, dataset, context, prompt, k):
        if name!='retrieval.candidates' or type(dataset) is not str or dataset not in self._datasets:
            raise ValueError("Unknown retrieval capability or dataset")
        query = Query.make(context,prompt,k,self.maximum)
        return self._datasets[dataset].candidates(query)

    def binding(self):
        return compile_program('retrieve',{'request':self.request})


from .text import Adaptive, TextIndex, Judgment
