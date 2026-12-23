#!/usr/bin/env python3
"""重算 fpga/clock_groups.txt（布局前每组寄存器用哪一级时钟）。改了 RTL 结构以后用，步骤见 fpga/skew.tcl 里的 ap_group_pairs。
   python scripts/clock_groups.py 组对文件[,组对文件2…] fpga/clock_groups.txt      给多个布局时取平均
做法：级别是整数，每对组要求"终点至少比起点晚几级"，是一组差分约束；最短路判断做不做得到，二分找最大的最差余量，
再在不低于它的前提下少动、少留紧路径。文件开头的注释会保留"""
import sys,math,collections
if len(sys.argv) < 3: sys.exit(__doc__)
srcs = sys.argv[1].split(','); out = sys.argv[2]
E = L = 3                                          # 最多提前、推后几级，和 fpga/skew.tcl 里的 SK_E、SK_L 一致
# 级差对建立余量的影响，和 fpga/skew.tcl 里的 sk_F 一致
def F(d,q): return (.226*d if d>0 else .247*d)-((.14 if q else .02) if d else 0)
G={}; acc=collections.defaultdict(list)
for fn in srcs:
    for l in open(fn,encoding='utf-8'):
        t=l.split()
        if t[0]=='G': G[t[1]]=(int(t[2]),t[3])
        elif t[0]=='Q': acc[(t[1],t[2],int(t[3]))].append((float(t[4]),int(t[5])))
n=len(srcs)
Q=[(u,v,q,(sum(x for x,_ in a)+(n-len(a))*(max(x for x,_ in a)+.3))/n,max(k for _,k in a)) for (u,v,q),a in acc.items()]
fix=lambda g: g not in G or G[g][1].startswith(('RAMD','RAMS','SRL')) or g.startswith(('u_uart','u_gpio','u_clint','u_apb'))
ids={'':0}
for u,v,*_ in Q:
    for g in (u,v): ids.setdefault(g,len(ids))
nm=list(ids); N=len(nm); S=[(ids[u],ids[v],q,s,k) for u,v,q,s,k in Q]
selfm=min([s for u,v,q,s,k in S if u==v]+[9])
R=range(-6,7)
def dmin(z,q):       # 最小的级差，使 F >= z
    for d in R:
        if F(d,q)>=z: return d
    return 99
def solve(lam):
    e=[(v,u,-dmin(lam-s,q)) for u,v,q,s,k in S if u!=v]
    for i in range(1,N): a,b=(0,0) if fix(nm[i]) else (L,E); e+=[(0,i,a),(i,0,b)]
    d=[0]*N
    for _ in range(300):
        ch=False
        for a,b,w in e:
            if d[a]+w<d[b]: d[b]=d[a]+w; ch=True
        if not ch: return [x-d[0] for x in d]
        if d[0]<-E-L-3: return None
def ev(x): return sorted((s+(F(x[v]-x[u],q) if u!=v else 0),nm[u],nm[v],q,k,x[u],x[v]) for u,v,q,s,k in S)
lo,hi=-1.,.6
while hi-lo>.002:
    m=(lo+hi)/2
    if solve(m): lo=m
    else: hi=m
print('最大的最差余量：自环 %.3f，其余 %.3f'%(selfm,lo)); lim=min(lo,selfm)
x=solve(min(lo,lim)) or solve(lo)
adj=collections.defaultdict(list)
for u,v,q,s,k in S:
    if u!=v: adj[u].append((v,q,s,-1,k)); adj[v].append((u,q,s,1,k))
T=.05
def cost(i,k):
    if k and fix(nm[i]): return 1e9
    c=.12*(k!=0)*(1+math.log2(G.get(nm[i],(1,))[0])/6)
    for m,q,s,g,cnt in adj[i]:
        y=s+F(g*(k-x[m]),q)
        if y<lim-1e-6: return 1e9
        if y<.45: c+=math.exp(-(y-.02)/T)*(1+math.log2(cnt)/4)
    return c
for it in range(80):
    ch=0
    for i in range(1,N):
        o=x[i]; b=(cost(i,o)-1e-9,o)
        for k in range(-E,L+1):
            c=cost(i,k)
            if c<b[0]: b=(c,k)
        if b[1]!=o: x[i]=b[1]; ch+=1
    if not ch: break
def show(t,x):
    w=ev(x); neg=[a for a in w if a[0]<0]
    print('%s：最差 %.3f，合计 %.2f（%d 对负，%d 条）；级别分布 %s'%(t,w[0][0],sum(a[0] for a in neg),len(neg),sum(a[4] for a in neg),sorted(collections.Counter(v for v in x if v).items())))
    return w
w=show('结果',x)
for a in w[:16]: print('  %.3f %s[%+d] -> %s[%+d] %s ×%d'%(a[0],a[1],a[5],a[2],a[6],'同区' if a[3] else '跨区',a[4]))
try:                                               # 和原来的表比一下
    M={}; head=[]
    for l in open(out,encoding='utf-8'):
        if l[:1]=='#': head.append(l)
        elif l.strip(): g,v=l.split(); M[g]=int(v)
    show('原来的表',[M.get(g,0) for g in nm])
except FileNotFoundError: head=[]
with open(out,'w',encoding='utf-8',newline='\n') as f:
    f.writelines(head)
    for i in sorted((i for i in range(1,N) if x[i]),key=lambda i:(x[i],nm[i])): f.write('%s %d\n'%(nm[i],x[i]))
