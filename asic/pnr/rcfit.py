# fit per-layer wire R and C (and via R) from a routed DEF + its extracted SPEF; also compares routed length with HPWL
# usage: python3 pnr/rcfit.py routed.def x.spef
import re, sys, collections
import numpy as np
L=['Metal1','Metal2','Metal3','Metal4','Metal5']; LI={l:i for i,l in enumerate(L)}
nets={}; pins=collections.Counter(); use={}; cur=None; dbu=1000.0; innets=False
pt=re.compile(r'\(\s*(\S+)\s+(\S+)(?:\s+\S+)?\s*\)')
last=None; layer=None
for l in open(sys.argv[1]):
    if l.startswith('UNITS'): dbu=float(l.split()[3])
    if l.startswith('NETS'): innets=True; continue
    if l.startswith('END NETS'): break
    if not innets: continue
    s=l.strip()
    if s.startswith('- '): cur=s.split()[1]; nets[cur]=[0.0]*5+[0]*4; use[cur]=''; bb={}; body=s
    if cur is None: continue
    m=re.search(r'\+ USE (\S+)',s)
    if m: use[cur]=m.group(1)
    m=re.search(r'(?:ROUTED|NEW)\s+(Metal\d)\s+(?:TAPER\s+)?(.*)',s)
    if m:
        lay=LI[m.group(1)]; rest=m.group(2); rest=re.sub(r'RECT \([^)]*\)','',rest); P=pt.findall(rest); x=y=None
        for a,b in P:
            nx=x if a=='*' else float(a); ny=y if b=='*' else float(b)
            if x is not None: nets[cur][lay]+=(abs(nx-x)+abs(ny-y))/dbu
            x,y=nx,ny
        v=re.search(r'\)\s*(Via(\d)\S*)',rest)
        if v and int(v.group(2))<=4: nets[cur][4+int(v.group(2))]+=1
    elif not s.startswith('+'): pins[cur]+=len(re.findall(r'\(\s*\S+\s+\S+\s*\)',s))
cap={}; res={}; names={}; c=None; sec=None; uc=ur=1.0
for l in open(sys.argv[2]):
    if l.startswith('*C_UNIT'): p=l.split(); uc=float(p[1])*{'FF':1.0,'PF':1000.0}[p[2]]
    elif l.startswith('*R_UNIT'): p=l.split(); ur=float(p[1])*{'OHM':1.0,'KOHM':1000.0}[p[2]]
    elif l.startswith('*NAME_MAP'): sec='map'
    elif l.startswith('*D_NET'): p=l.split(); c=names.get(p[1],p[1]); cap[c]=float(p[2])*uc; res[c]=0; sec=None
    elif l.startswith('*RES'): sec='res'
    elif l.startswith(('*END','*CONN','*CAP','*PORTS')): sec=None
    elif sec=='map' and l.startswith('*'):
        p=l.split(); names[p[0]]=p[1] if len(p)>1 else ''
    elif sec=='res' and l[:1].isdigit(): res[c]+=float(l.split()[3])*ur
K=[k for k in nets if k in cap and sum(nets[k][:5])>20]; X=np.array([nets[k]+[pins[k]] for k in K]); C=np.array([cap[k] for k in K]); R=np.array([res[k] for k in K])
print('nets',len(nets),'matched long nets',len(K),'units',uc,ur)
A=np.hstack([X[:,:5],X[:,9:10]]); f=np.linalg.lstsq(A,C,rcond=None)[0]; print('cap  fF/um M1..M5:',np.round(f[:5],4),' per pin fF:',round(f[5],2))
g=np.linalg.lstsq(X[:,:9],R,rcond=None)[0]; print('res ohm/um M1..M5:',np.round(g[:5],3),' via1..4 ohm:',np.round(g[5:],2))
T=np.array([nets[k][:5] for k in nets]).sum(0); print('wire mm per layer',np.round(T/1000,1),'total %.1f mm'%(T.sum()/1000)); print('mean cap %.4f fF/um'%((C-f[5]*X[:,9]).sum()/X[:,:5].sum()))
for k in sorted([k for k in K if use[k]=='CLOCK'],key=lambda k:-sum(nets[k][:5]))[:12]: print('CLK %-16s len %6.0f  C %7.1f fF  R %6.0f ohm  layers %s pins %d'%(k,sum(nets[k][:5]),cap[k],res[k],np.round(nets[k][:5]).astype(int),pins[k]))
Lt=X[:,:5].sum(1)
for a,b in ((20,60),(60,150),(150,400),(400,1000),(1000,1e9)):
    s=(Lt>=a)&(Lt<b); print('len %5.0f-%-6.0f nets %6d  R/len %.3f ohm/um  C/len %.4f'%(a,b,s.sum(),R[s].sum()/Lt[s].sum(),C[s].sum()/Lt[s].sum()))
