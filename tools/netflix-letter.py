"""Netflix once more. The letter is the clean middle of many pictures of itself, the beams are smoothed along their own direction, and the film
is twice as wide in pixels (each of them half as wide), because a film keeps its color at half the detail and red on black is nothing but color."""
import sys
src=open('/home/claude/popcorn-iphone/tools/netflix3.py').read()
src=src.replace("if len(sys.argv)<2: sys.exit()\n","").replace("P=np.load('/tmp/i/nf.npz')['p']; ","").replace("np.savez('/tmp/i/nf.npz',a=a,b=b,p=p)","P=p")
exec(src[:src.index("Q=(900,1100)")])
S=2*s; Q=(1800,2200)       # twice as fine both ways; made half as high at the end
def put(g,z): return cv2.warpAffine(g.astype(np.float32),np.float32([[z,0,Q[0]/2-960*z],[0,z,Q[1]/2-540*z]]),Q,flags=cv2.INTER_LANCZOS4)
def level(g): return np.clip((g-6)*255/249,0,241)
ref=30; R0=put(red[ref],S); acc=[]; ok=[]
small=lambda g:cv2.resize(np.clip(g,0,255).astype(np.uint8),None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA)
for j in range(20,44):
    g=put(red[j],S*wb[ref]/wb[j]); M=np.eye(2,3,dtype=np.float32)
    try: c,M=cv2.findTransformECC(small(R0),small(g),M,cv2.MOTION_AFFINE,(3,60,1e-6),None,5)
    except cv2.error: continue
    M[:,2]*=2; g=cv2.warpAffine(g,M,Q,flags=cv2.INTER_CUBIC|cv2.WARP_INVERSE_MAP); e=np.abs(cv2.GaussianBlur(g,(0,0),3)-cv2.GaussianBlur(R0,(0,0),3)).mean(); print(j,round(j/24,2),round(c,5),round(float(e),2)); acc.append((j,e,g))
good=[g for j,e,g in acc if e<np.median([x[1] for x in acc])*1.6][:16]; print('clean ones',len(good))
m=np.median(np.stack(good),0).astype(np.float32); m=cv2.bilateralFilter(m,0,9,7)
for _ in range(2): m=crisp(m)
np.save('/tmp/nf/master.npy',m); cv2.imwrite('/tmp/nf/master.png',m[500:1700,300:1500])
# ---- the letter: its two slanted edges are straight, its faces even, its shadows soft
m=np.load('/tmp/nf/master.npy'); H2,W2=m.shape; body=cv2.GaussianBlur(m,(0,0),1)
rows=np.where((body>200).any(1))[0]; t0,t1=rows[0],rows[-1]
def edges(y):
    x=np.where(body[y]>193)[0]; return x[0],x[-1]
ys=np.arange(t0+60,t1-70); E=np.array([edges(y) for y in ys],float)
def line(v):
    k=np.ones(len(ys),bool)
    for _ in range(6): p=np.polyfit(ys[k],v[k],1); d=np.abs(v-np.polyval(p,ys)); k=d<max(2,1.5*np.median(d))
    return p
pl,pr=line(E[:,0]),line(E[:,1]); print('slopes',pl,pr)
yy,xx=np.mgrid[0:H2,0:W2].astype(np.float32); L=np.polyval(pl,yy)-.5; R=np.polyval(pr,yy)+.5
gray=(body>60)&(body<=196); white=np.median(m[body>230]); face=np.median(m[(body>120)&(body<160)])
inside=(xx>L)&(xx<R)&(yy>t0+4)&(yy<t1-4)
post=((body>60)&~((xx>L-9)&(xx<R+9))).astype(np.float32)        # the dark faces with their shadows, without what is near the slant
num=cv2.GaussianBlur(m*post,(0,0),13); den=cv2.GaussianBlur(post,(0,0),13); soft=num/np.maximum(den,1e-3)
solid=cv2.morphologyEx(((body>60)).astype(np.uint8),cv2.MORPH_CLOSE,np.ones((9,9))).astype(np.float32)
cols=np.where((body[(t0+t1)//2-0:(t0+t1)//2+1]>60).any(0))[0]
# under the slant: which of the two posts goes on there
def span(y0,y1,left):
    b=(body[y0:y1]>60).mean(0)>.6; x=np.where(b)[0]; return x
lx=span(t1-260,t1-120,True); lx=lx[lx<np.polyval(pl,t1-260)-20]; rx=span(t0+120,t0+260,False); rx=rx[rx>np.polyval(pr,t0+260)+20]; print('posts',lx[0],lx[-1],rx[0],rx[-1])
def cover(a,b): return np.clip(xx-a+.5,0,1)*np.clip(b-xx+.5,0,1)
posts=np.maximum(cover(lx[0],lx[-1])*(xx<L+30),cover(rx[0],rx[-1])*(xx>R-30))
top=np.array([np.where(body[:,x]>70)[0][[0,-1]] if (body[:,x]>70).any() else (0,0) for x in range(W2)],float)
o=m.copy(); slant=np.clip(xx-L+.5,0,1)*np.clip(R-xx+.5,0,1)
mid=(yy>t0+3)&(yy<t1-26); near=(xx>L-14)&(xx<R+14)&mid
back=soft*posts; o=np.where(near,back*(1-slant)+white*slant,o)
flat=(~near)&(post>0)&(cv2.erode(solid,np.ones((9,9)))>0); o=np.where(flat,soft,o)
o=np.where(inside&(slant>=1)&mid,white,o); o[cv2.dilate(solid,np.ones((7,7)))==0]=0
np.save('/tmp/nf/master2.npy',o.astype(np.float32)); cv2.imwrite('/tmp/nf/master2.png',np.clip(o,0,255).astype('uint8')[500:1700,300:1500])
