"""Offline listwise LoRA training and local scoring for Qwen3-Reranker-0.6B."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import sys
import time

import torch
from torch import nn
from safetensors.torch import load_file, save_file
from transformers import AutoModelForCausalLM, AutoTokenizer

BASE = 'Qwen/Qwen3-Reranker-0.6B'
REVISION = 'e61197ed45024b0ed8a2d74b80b4d909f1255473'
PREFIX = ('<|im_start|>system\nDecide if the document satisfies the query under the given instruction. '
          'Respond only with "yes" or "no".<|im_end|>\n<|im_start|>user\n')
SUFFIX = '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n'
INSTRUCTION = 'Retrieve the recorded observation or plan most useful for answering the query in context.'


class LowRank(nn.Module):
    """Train the residual in FP32, leaving the original linear layer frozen."""
    def __init__(self, base, rank):
        super().__init__()
        self.base = base
        self.A = nn.Parameter(torch.randn(rank,base.in_features,device=base.weight.device)*.02)
        self.B = nn.Parameter(torch.zeros(base.out_features,rank,device=base.weight.device))

    def forward(self, x):
        residual = nn.functional.linear(nn.functional.linear(x.float(),self.A),self.B)
        return self.base(x) + (2*residual).to(x.dtype)


class Reranker:
    def __init__(self, folder, adapter=None, device='cuda'):
        self.device = device
        self.tokenizer = AutoTokenizer.from_pretrained(folder,local_files_only=True,padding_side='left')
        model = AutoModelForCausalLM.from_pretrained(folder,local_files_only=True,use_safetensors=True,
                  torch_dtype=torch.float16 if device=='cuda' else torch.float32,attn_implementation='sdpa')
        model.requires_grad_(False).eval().to(device)
        self.body = model.model
        # Only the two relevant logits at the last position are needed.
        ids = [self.tokenizer.convert_tokens_to_ids(t) for t in ('yes','no')]
        self.head = model.lm_head.weight[ids].float()
        self.params = {}
        for i,layer in enumerate(self.body.layers):
            if i < len(self.body.layers)-12:
                continue
            for name in ('q_proj','v_proj'):
                proj = LowRank(getattr(layer.self_attn,name),8)
                setattr(layer.self_attn,name,proj)
                for part in ('A','B'):
                    self.params[f'{i}.{name}.{part}'] = getattr(proj,part)
        if adapter:
            tensors = load_file(str(adapter))
            if tensors.keys()!=self.params.keys():
                raise ValueError('Unexpected adapter keys')
            with torch.no_grad():
                for name,param in self.params.items():
                    w=tensors[name]
                    if w.shape!=param.shape or not torch.isfinite(w).all():
                        raise ValueError('Invalid adapter weights')
                    param.copy_(w)

    def batch(self, prompt, context, docs):
        def plain(s):
            return s.replace('<|','< |')
        query = plain(prompt)+('\nContext: '+plain(context) if context else '')
        prefix = self.tokenizer.encode(PREFIX+'<Instruct>: '+INSTRUCTION+'\n<Query>: ',add_special_tokens=False)
        suffix = self.tokenizer.encode(SUFFIX,add_special_tokens=False)
        q = self.tokenizer.encode(query,add_special_tokens=False)[:256]
        rows = [prefix+q+self.tokenizer.encode('\n<Document>: '+plain(doc),
                                              add_special_tokens=False)[:192]+suffix for doc in docs]
        return self.tokenizer.pad({'input_ids':rows},padding=True,return_tensors='pt').to(self.device)

    def logits(self,batch):
        h = self.body(**batch,use_cache=False).last_hidden_state[:,-1].float()
        values = nn.functional.linear(h,self.head)
        score = values[:,0]-values[:,1]
        if not torch.isfinite(score).all():
            raise ValueError('Nonfinite reranker output')
        return score

    @torch.inference_mode()
    def score(self, prompt, context, docs):
        scores=[]
        for start in range(0,len(docs),4):
            scores.extend(self.logits(self.batch(prompt,context,docs[start:start+4])).tolist())
        return scores


def scored(model, case):
    return model.score(case['prompt'],case['context'],[item['text'] for item in case['items']])


def evaluate(model, cases):
    ranks=[]
    for case in cases:
        items=case['items']
        scores=scored(model,case) if model else [-i for i in range(len(items))]
        order=sorted(range(len(scores)),key=scores.__getitem__,reverse=True)
        ranks.append(next((j for j,i in enumerate(order,1) if items[i]['label']>0),None))
    return dict(n=len(ranks),top1=ranks.count(1),top5=sum(bool(i and i<=5) for i in ranks),
                recall=sum(bool(i) for i in ranks),mrr=round(sum(1/i for i in ranks if i)/len(ranks),4),
                ranks=ranks)


def train(model,path,out,epochs,seed):
    cases=[json.loads(s) for s in path.read_text().splitlines() if s.strip()]
    train=[c for c in cases if c['split']=='train']
    test=[c for c in cases if c['split']=='test']
    if not train or not test:
        raise ValueError('Need training and held-out lists')
    keys=lambda rows:{tuple(' '.join(c[k].casefold().split()) for k in ('prompt','context')) for c in rows}
    if keys(train)&keys(test):
        raise ValueError('Overlapping prompts and contexts')
    out.mkdir(mode=0o700,parents=True,exist_ok=False)
    report=dict(base=BASE,revision=REVISION,seed=seed,epochs=epochs,
                data=hashlib.sha256(path.read_bytes()).hexdigest(),train=len(train),
                parameters=sum(p.numel() for p in model.params.values()),
                input=evaluate(None,test),loss=[])
    start=time.monotonic()
    report['base_model']=evaluate(model,test)
    print(json.dumps(report),flush=True)
    rng=random.Random(seed)
    optimizer=torch.optim.AdamW(model.params.values(),lr=8e-5,weight_decay=.01)
    for epoch in range(epochs):
        rng.shuffle(train)
        losses=[]
        optimizer.zero_grad(set_to_none=True)
        for i,c in enumerate(train):
            labels=torch.tensor([h['label'] for h in c['items']],device=model.device,dtype=torch.float32)
            if not labels.sum()>0 or not torch.isfinite(labels).all() or (labels<0).any():
                raise ValueError('Invalid relevance labels')
            batch=model.batch(c['prompt'],c['context'],[h['text'] for h in c['items']])
            scores=model.logits(batch)
            target=labels/labels.sum()
            loss=-(target*torch.log_softmax(scores/2,dim=0)).sum()
            (loss/min(4,len(train)-(i//4)*4)).backward()
            losses.append(loss.item())
            if (i+1)%4==0 or i+1==len(train):
                nn.utils.clip_grad_norm_(list(model.params.values()),1.0,error_if_nonfinite=True)
                optimizer.step()
                optimizer.zero_grad(set_to_none=True)
        report['loss'].append(round(sum(losses)/len(losses),5))
        print('epoch',epoch+1,report['loss'][-1],flush=True)
    save_file({k:v.detach().cpu() for k,v in model.params.items()},str(out/'adapter.safetensors'),
              metadata={'base':BASE,'revision':REVISION})
    report['adapted']=evaluate(model,test)
    report['seconds']=round(time.monotonic()-start,2)
    if model.device=='cuda':
        report['peak_mib']=round(torch.cuda.max_memory_allocated()/2**20)
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    with (out/'scores.jsonl').open('x') as f:
        for case in cases:
            if case['split']=='train':
                f.write(json.dumps(dict(case,logits=scored(model,case)))+'\n')
    print(json.dumps(report),flush=True)


def main():
    os.umask(0o077)
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--model',type=Path,required=True)
    p.add_argument('--device',choices=('cuda','cpu'),default='cuda')
    commands=p.add_subparsers(dest='action',required=True)
    fit=commands.add_parser('train')
    fit.add_argument('lists',type=Path)
    fit.add_argument('out',type=Path)
    fit.add_argument('--epochs',type=int,default=2)
    commands.add_parser('serve').add_argument('--adapter',type=Path)
    args=p.parse_args()
    seed=24
    torch.manual_seed(seed)
    model=Reranker(args.model,getattr(args,'adapter',None),args.device)
    if args.action=='train':
        if not 1<=args.epochs<=20:
            raise ValueError('Use 1 to 20 epochs')
        train(model,args.lists,args.out,args.epochs,seed)
    else:
        print(json.dumps(dict(ready=True,model=BASE)),flush=True)
        for line in sys.stdin:
            row=json.loads(line)
            print(json.dumps(model.score(row['prompt'],row['context'],row['docs'])),flush=True)


if __name__=='__main__':
    main()
