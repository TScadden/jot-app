import sys, math
from PIL import Image, ImageDraw
import numpy as np
a=np.asarray(Image.open(sys.argv[1]).convert('RGB')).astype(float)
R,G,B=a[...,0],a[...,1],a[...,2]
lum=a.mean(axis=2)
shape = lum>110                       # page + both fold halves (bg/glow excluded)
dark = (R<0x68)&(B>0xA0)&(B<0xE8)
fold = shape&(lum<215)&(B>0xA0)&(R<0xA0)
def minrect(mask):
    ys,xs=np.nonzero(mask); pts=np.stack([xs+0.5,ys+0.5],1)
    best=None
    for t10 in range(0,900):
        t=math.radians(t10/10)
        c,s=math.cos(t),math.sin(t)
        u=pts@[c,s]; v=pts@[-s,c]
        area=(u.max()-u.min())*(v.max()-v.min())
        if best is None or area<best[0]: best=(area,t,u.min(),u.max(),v.min(),v.max())
    area,t,u0,u1,v0,v1=best
    c,s=math.cos(t),math.sin(t)
    corners=[(u*c-v*s,u*s+v*c) for u,v in [(u0,v0),(u1,v0),(u1,v1),(u0,v1)]]
    return math.degrees(t),u1-u0,v1-v0,corners
for name,m in [('shape',shape),('fold',fold),('dark',dark)]:
    d,w,h,cs=minrect(m); print(name,'angle %.1f size %.1fx%.1f'%(d,w,h),[(round(x,1),round(y,1)) for x,y in cs], 'px',m.sum())
