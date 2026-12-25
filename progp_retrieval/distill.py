"""Train query and document projections against reranker lists, without a GPU at serving time."""
import hashlib
import numpy as np


def normalized(x):
    return x / np.maximum(np.linalg.norm(x,axis=-1,keepdims=True),1e-6)


def softmax(x):
    z = np.exp(x - np.max(x,axis=-1,keepdims=True))
    return z/z.sum(axis=-1,keepdims=True)


class Towers:
    def __init__(self, query, document, encoder):
        if query.shape!=document.shape or query.ndim!=2 or min(query.shape)<1:
            raise ValueError('Mismatched projection shapes')
        if not np.isfinite(query).all() or not np.isfinite(document).all():
            raise ValueError('Nonfinite projection weights')
        self.query = query.astype('<f4')
        self.document = document.astype('<f4')
        self.encoder = encoder
        self.width = query.shape[1]
        self.version = hashlib.sha256(self.query.tobytes()+self.document.tobytes()+encoder.encode()).hexdigest()

    def save(self, path):
        with path.open('xb') as stream:
            np.savez(stream,query=self.query,document=self.document,encoder=self.encoder)

    @classmethod
    def load(cls,path,encoder):
        with np.load(path,allow_pickle=False) as data:
            if data['encoder'].item()!=encoder:
                raise ValueError('Ranking model belongs to another encoder')
            return cls(data['query'],data['document'],encoder)

    @classmethod
    def fit(cls, cases, encode, encoder, width=64, steps=80):
        # Distinct item embeddings are reused across lists. The two sides start
        # with a shared random projection and receive separate gradients.
        cases=list(cases)
        if not cases or any(c['split']!='train' for c in cases):
            raise ValueError('Only training lists are allowed')
        keys = list(dict.fromkeys(h['text'] for c in cases for h in c['items']))
        index = {s:i for i,s in enumerate(keys)}
        ids = np.array([[index[h['text']] for h in c['items']] for c in cases])
        D = np.stack([encode(k) for k in keys]).astype('f')
        Q = np.stack([encode(c['prompt']) if not c['context'] else
                      .6*encode(c['prompt'])+.4*encode(c['context']) for c in cases]).astype('f')
        logits = np.asarray([c['logits'] for c in cases],dtype='f')
        if logits.shape!=ids.shape or not np.isfinite(logits).all():
            raise ValueError('Expected aligned teacher scores')
        targets = softmax(logits/2)
        w = np.stack([np.random.default_rng(24).normal(0,.04,(D.shape[1],width))]*2).astype('f')
        m,v = np.zeros_like(w),np.zeros_like(w)
        history = []
        for step in range(1,steps+1):
            q,d = Q @ w[0], D @ w[1]
            a,b = normalized(q),normalized(d)
            pred = softmax(8*np.einsum('ij,ikj->ik',a,b[ids]))
            history.append(float(-(targets*np.log(np.maximum(pred,1e-9))).sum()/len(cases)))
            grad = (pred-targets)*(8/len(cases))
            da = np.einsum('ik,ikj->ij',grad,b[ids])
            db = np.zeros_like(b)
            np.add.at(db,ids,grad[:,:,None]*a[:,None,:])

            def backward(src,y,dy):
                tangent = dy-y*(dy*y).sum(axis=1,keepdims=True)
                return tangent/np.maximum(np.linalg.norm(src,axis=1,keepdims=True),1e-6)
            g = np.stack([Q.T@backward(q,a,da),D.T@backward(d,b,db)])
            m = .9*m+.1*g
            v = .999*v+.001*g*g
            w -= .002*(m/(1-.9**step))/(np.sqrt(v/(1-.999**step))+1e-8)
        return cls(*w,encoder),history
