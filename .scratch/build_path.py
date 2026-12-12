import sys, math
from PIL import Image, ImageDraw
import numpy as np
a=np.asarray(Image.open(sys.argv[1]).convert('RGB')).astype(float)
R,B=a[...,0],a[...,2]; lum=a.mean(axis=2)
TL=np.array([149.1,185.4]); TR=np.array([327.1,149.1]); BL=np.array([185.4,364.0])
su=np.linalg.norm(TR-TL); sv=np.linalg.norm(BL-TL)
eu=(TR-TL)/su; ev=(BL-TL)/sv
L=lambda u,v: TL+u*eu+v*ev
page=[L(0,0),L(su,0),L(su,sv),L(0,sv)]
U0,V0=119.4,123.0
k,b=-1.041,308.31             # fitted diagonal u = k*v + b
hole=[L(U0,V0),L(k*V0+b,V0),L(U0,(U0-b)/k)]
# verify: rasterize at 4x, compare with icon silhouette (page + light corner, dark triangle out)
S=4; im=Image.new('L',(512*S,512*S),0); d=ImageDraw.Draw(im)
d.polygon([tuple(p*S) for p in page],fill=255); d.polygon([tuple(p*S) for p in hole],fill=0)
ras=np.asarray(im.resize((512,512),Image.BOX))>127
dark=(R<0x68)&(B>0xA0)&(B<0xE8)
sil=(lum>110)&~dark
diff=(ras!=sil); print('silhouette px',sil.sum(),'diff px',diff.sum())
# diff pixels: are they all edge pixels (within 1.5px of a polygon edge)?
ys,xs=np.nonzero(diff)
def segd(p,a_,b_):
    ab=b_-a_; t=np.clip(((p-a_)@ab)/(ab@ab),0,1); return np.linalg.norm(p-(a_+np.outer(t,ab)),axis=1)
P=np.stack([xs+0.5,ys+0.5],1)
edges=[(page[i],page[(i+1)%4]) for i in range(4)]+[(hole[i],hole[(i+1)%3]) for i in range(3)]
dm=np.min([segd(P,x,y) for x,y in edges],axis=0); print('max diff distance from an edge %.2f px'%dm.max())
allp=np.array(page+hole); x0,y0=allp.min(0); x1,y1=allp.max(0)
sc=24/(y1-y0); W=(x1-x0)*sc
f=lambda p:'%.2f,%.2f'%((p[0]-x0)*sc,(p[1]-y0)*sc)
path='M'+'L'.join(f(p) for p in page)+'Z M'+'L'.join(f(p) for p in hole)+'Z'
print('viewport %.2f x 24'%W); print(path)
open('.scratch/path.txt','w').write('viewport %.2f x 24\n%s\n'%(W,path))
