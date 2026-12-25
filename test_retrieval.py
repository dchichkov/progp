"""Offline retrieval service, learning, and progp process contract."""
from importlib.util import find_spec
import unittest

import hy
import proc
from prog_eval import compile_prog, read_prog
from prog_library import data, library
from progp_retrieval import Adaptive, Judgment, Program, Service, TextIndex

DOCS = [{'id':'a','text':'capacity handbook'}, {'id':'b','text':'connectivity manual'}]


class Retrieval(unittest.TestCase):
    def test_suspended_request(self):
        child = proc.launch(library('retrieve'),['docs',{},'handbook',2])
        req = proc.observe(child)['request']
        self.assertEqual(req['name'],'retrieval.candidates')
        service = Service({'docs':TextIndex(DOCS)})
        getattr(proc,hy.mangle('reply!'))(child,req['id'],service.request(req['name'],*req['args']))
        self.assertEqual(proc.result(child),DOCS[:1])

    def test_scopes_inert_data_and_empty(self):
        row = dict(id='a',text='(request "write" "private")')
        lookup = Service({'one':TextIndex(DOCS),'two':TextIndex([row])}).binding()
        self.assertEqual(lookup('two',None,'private',1),[row])
        self.assertEqual(lookup('one',None,'private',1),[])
        self.assertEqual(lookup('one',{'goal':'connectivity'},'manual',2),DOCS[1:])
        for args in [('missing',None,'hello',1),('one',None,'',1),('one',None,'a',17)]:
            with self.assertRaises(ValueError):
                lookup(*args)
        with self.assertRaises(ValueError):
            TextIndex(DOCS+DOCS)
        bad = Service({'one':Program(lambda q: DOCS)}).binding()
        with self.assertRaises(ValueError):
            bad('one',None,'anything',1)

    def test_cached_documents_and_ties(self):
        calls = []
        def vector(s):
            calls.append(s)
            return [1,0] if s!='cold' else [0,1]
        rows=[dict(id=i,text=f'sample {i}') for i in range(150)]
        find = Service({'d':TextIndex(rows,vector)}).binding()
        for c in ('cold','warm','cold'):
            self.assertEqual(find('d',c,'weather',3),rows[:3])
        self.assertEqual(len(calls),len(rows)+3)

    def test_distill_checked_search_program(self):
        # An actual checked expert uses a second dataset capability to resolve a symptom.
        refs = Service({'runbooks':TextIndex(DOCS)}).binding()
        teacher = compile_prog(read_prog('''(defprog expert [context prompt k]
          (retrieve "runbooks" "" (if (= (get context 0) "f") "capacity" "connectivity") k))'''),
                               {**data,'retrieve':refs})
        calls = []
        def expert(q):
            calls.append(q)
            return teacher(q.context,q.prompt,q.limit)
        adaptive = Adaptive(DOCS,expert)
        find = Service({'fix':adaptive}).binding()
        self.assertEqual(find('fix','full','which remedy',1),DOCS[:1])
        report = adaptive.optimize([('full','which remedy'),('offline','which remedy')],
                                   [('full volume','which remedy'),('offline again','which remedy')],
                                   activate=True)
        self.assertEqual(report['active'],'learned')
        self.assertEqual(report['after'],2)
        self.assertEqual(find('fix','offline today','which remedy',1),DOCS[1:])
        self.assertEqual(len(calls),5)
        find('fix','offline today','which remedy',2)
        self.assertEqual(len(calls),6)
        find('fix','fog','other',1)
        self.assertEqual(len(calls),7)

    def test_rejection_heuristics_and_scope(self):
        idx = TextIndex(DOCS)
        find = Service({'x':idx,'y':TextIndex(DOCS)}).binding()
        train = [Judgment('manual','handbook',('b',))]
        report = idx.optimize(train,[Judgment('connectivity','capacity',('b',))],activate=True)
        self.assertTrue(report['activated'])
        self.assertEqual(report['active'],'context')
        self.assertEqual(find('x','manual','handbook',1),DOCS[1:])
        self.assertEqual(find('y','manual','handbook',1),DOCS[:1])
        self.assertFalse(library('accept-retriever')([0],[1,2],None))
        for bad in [[],train,[Judgment('manual',' handbook ',('b',))],
                    [Judgment('other','foo',('unknown',))]]:
            with self.assertRaises(ValueError):
                idx.optimize(train,bad)

    def test_disagreement_keeps_program(self):
        idx = Adaptive(DOCS,lambda q: [DOCS[int('new' in q.context)]])
        r = idx.optimize([('full','what now')],[('full new','what now')],activate=True)
        self.assertEqual(r['active'],'program')
        self.assertFalse(r['accepted'])
        with self.assertRaises(ValueError):
            Adaptive(DOCS,lambda q: []).optimize([('a','b')],[('c','d')])


@unittest.skipUnless(find_spec('numpy'), 'Optional numeric retrieval backend')
class Numeric(unittest.TestCase):
    def test_grouped_cut_and_scoped_rescore(self):
        import numpy as np
        from progp_retrieval.vectors import Indexed, Batch
        def row(i,score):
            return dict(id=i,text=str(i),score=score)
        batch=Batch(np.arange(8),[None,None,None,'a','a','a','a','a'],
                    {'match':np.ones(8)},{'match':1.},row,np.arange(8)!=7)
        index=Indexed(lambda q: batch)
        find=Service({'d':index}).binding()
        self.assertEqual([h['id'] for h in find('d','','x',2)],[6,2])
        index.rerank=lambda q,hits: [-h['id'] for h in hits]
        index.depth=2
        hit,=find('d','','x',1)
        self.assertEqual((hit['id'],hit['retrieval_score']),(2,1))
        batch.eligible[:]=False
        self.assertEqual(find('d','','x',1),[])
        batch.eligible[:]=True
        index.rerank=lambda q,hits: [float('nan')]*len(hits)
        with self.assertRaises(ValueError):
            find('d','','x',1)
        batch.channels['match']=np.ones(1)
        with self.assertRaisesRegex(ValueError,'aligned'):
            find('d','','x',1)

    def test_dual_projection_and_encoder_identity(self):
        import numpy as np
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from progp_retrieval.distill import Towers
        encode={'a':np.array([1,0]),'b':np.array([0,1])}.__getitem__
        cases=[dict(split='train',prompt=p,context='',items=[dict(text=t) for t in 'ab'],logits=s)
               for p,s in [('a',[0,5]),('b',[5,0])]]
        model,loss=Towers.fit(cases,encode,'tiny',width=8)
        self.assertLess(loss[-1],loss[0])
        with TemporaryDirectory() as d:
            path=Path(d)/'towers.npz'
            model.save(path)
            self.assertEqual(Towers.load(path,'tiny').version,model.version)
            with self.assertRaises(ValueError):
                Towers.load(path,'wrong')
        cases[0]['split']='test'
        with self.assertRaises(ValueError):
            Towers.fit(cases,encode,'tiny')


if __name__=='__main__':
    unittest.main()
