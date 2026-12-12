import sys, math
from PIL import Image
import numpy as np
a=np.asarray(Image.open(sys.argv[1]).convert('RGB')).astype(float)
R,G,B=a[...,0],a[...,1],a[...,2]; lum=a.mean(axis=2)
TL=np.array([149.1,185.4]); TR=np.array([327.1,149.1]); BL=np.array([185.4,364.0])
eu=(TR-TL)/np.linalg.norm(TR-TL); ev=(BL-TL)/np.linalg.norm(BL-TL)
print('rot deg',math.degrees(math.atan2(eu[1],eu[0])),'side',np.linalg.norm(TR-TL),np.linalg.norm(BL-TL),'ortho',eu@ev)
ys,xs=np.mgrid[0:512,0:512]; P=np.stack([xs+0.5,ys+0.5],-1)-TL
U=P@eu; V=P@ev
dark=(R<0x68)&(B>0xA0)&(B<0xE8)
light=(R>0x68)&(R<0x90)&(B>0xE8)
for n,m in [('dark',dark),('light',light)]:
    u,v=U[m],V[m]; print(n,'u %.1f..%.1f v %.1f..%.1f'%(u.min(),u.max(),v.min(),v.max()),'n',m.sum(),'u+v %.1f..%.1f'%((u+v).min(),(u+v).max()))
# fold edges: along row v=150 find where dark starts in u; along col u=150 find v start
for vv in (130,150,170):
    m=dark&(abs(V-vv)<0.5); print('v',vv,'dark u from',U[m].min() if m.any() else None)
for uu in (130,150,170):
    m=dark&(abs(U-uu)<0.5); print('u',uu,'dark v from',V[m].min() if m.any() else None)
for n,m in [('dark',dark),('light',light)]:
    d=(U-V)[m]; print(n,'u-v pct 1/50/99: %.1f %.1f %.1f'%tuple(np.percentile(d,[1,50,99])))
    print(n,'centroid u %.1f v %.1f'%(U[m].mean(),V[m].mean()))
inner=(U>2)&(U<179)&(V>2)&(V<179)
for n,m in [('dark',dark&inner),('light',light&inner)]:
    s=(U+V)[m]; print(n,'inner u+v pct 0/1/99/100: %.1f %.1f %.1f %.1f'%tuple(np.percentile(s,[0,1,99,100])),'umin %.2f vmin %.2f'%(U[m].min(),V[m].min()))
# boundary: pixels of fold where dark & light meet; fit u = a*v + b
pts=[]
for vv in np.arange(128,178,2.0):
    band=inner&(abs(V-vv)<0.6)
    d=U[band&dark]; l=U[band&light]
    if len(d) and len(l): pts.append((vv,(d.max()+l.min())/2))
pts=np.array(pts); a_,b_=np.polyfit(pts[:,0],pts[:,1],1); print('diag u = %.3f*v + %.2f'%(a_,b_))
print('diag at v=123.0 -> u %.2f ; at v=182.25 -> u %.2f'%(a_*123+b_, a_*182.25+b_))
