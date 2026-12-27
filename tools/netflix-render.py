import sys
which=sys.argv[1]
src=open('/home/claude/popcorn-iphone/tools/netflix3.py').read().replace("if len(sys.argv)<2: sys.exit()\n","").replace("P=np.load('/tmp/i/nf.npz')['p']; ","").replace("np.savez('/tmp/i/nf.npz',a=a,b=b,p=p)","P=p")
exec(src[:src.index("Q=(900,1100)")])
r=sp.run(['ffmpeg','-v','error','-i',S60,'-frames:v','62','-vf','extractplanes=y','-pix_fmt','gray','-f','rawvideo','-'],capture_output=True).stdout
first=[np.clip((np.frombuffer(r[i*2073600:(i+1)*2073600],'uint8').reshape(1080,1920).astype(np.float32)-16)/219/.299*255,0,255) for i in range(62)]
W,H,s,fx=(1290,2796,1.5,2) if which=='phone' else (2560,1440,4/3,1); X=W*fx
MA=np.load('/tmp/nf/master2.npy').astype(np.float32); REF=30; S=3.
if which!='phone': MA=cv2.GaussianBlur(MA,(0,0),.7)
else: MA=cv2.GaussianBlur(MA,(1,0) if 0 else (1,5),sigmaX=.01,sigmaY=.7)
level=lambda g:np.clip((g-6)*255/249,0,241)
def place(g,z,cx,cy): return cv2.warpAffine(g,np.float32([[z*fx,0,X/2-cx*z*fx],[0,z,H/2-cy*z]]),(X,H),flags=cv2.INTER_CUBIC)
def fine(g,z):      # one picture of the film: cleaned, its edges pulled together at 3 times its size, then put in place
    c=g[240:840,660:1260]; c=cv2.bilateralFilter(c,0,14,2.2); b=cv2.resize(c,None,fx=3,fy=3,interpolation=cv2.INTER_CUBIC)
    b=level(crisp(crisp(np.clip(b,0,255)))); return place(b,z/3,900-.0,900-.0)
def letter(t):
    q=max(0,P[0]*t+P[1])*24; size=np.interp(q,np.arange(len(wb)),wb); u=min(1,max(0,(q-40.5)/2.5)); o=0
    if u<1: o=place(MA,s*size/wb[REF]/S,900,1100)*(1-u)
    if u>0:
        i=min(int(q),58); f_=min(1,q-i); 
        for j,v in((i,1-f_),(i+1,f_)):
            if v>.02: o=o+fine(red[j].astype(np.float32),s*size/wb[j])*v*u
    return np.clip(o,0,241)
def beams(g):
    g=g.astype(np.float32); vb=cv2.GaussianBlur(g,(1,0) if 0 else (1,75),sigmaX=.01,sigmaY=16); d=cv2.GaussianBlur(np.abs(g-vb).max(2),(0,0),2.5); w_=np.exp(-(d/11)**2)[...,None]; g=g*(1-w_)+vb*w_
    e=g-cv2.GaussianBlur(g,(0,0),1.3); return np.clip(g+.9*e,0,255)
out=f'/tmp/nf/netflix-{which}.mp4'; test=len(sys.argv)>2; T=[int(x) for x in sys.argv[2:]] if test else range(N)
if not test: w=sp.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','bgr24','-s',f'{X}x{H}','-r','60','-i','-','-i',S60,'-map','0:v','-map','1:a','-t',str(N/60),'-af',f'volume=-5.6dB,alimiter=limit=0.84:level=false,afade=t=out:st={N/60-.35}:d=0.35','-vf',f'scale=out_color_matrix=bt709:out_range=tv,setsar=1/{fx},format=yuv420p','-c:v','libx265','-preset','fast','-crf','15','-x265-params','log-level=error','-tag:v','hvc1','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-c:a','aac','-b:a','192k','-ar','48000','-movflags','+faststart',out],stdin=sp.PIPE)
F,T2=1.72,1.95
for n in T:
    t=n/60; v=min(1,max(0,(t-F)/(T2-F))); o=np.zeros((H,X,3),np.float32)
    if v>0: o=cv2.warpAffine(beams(A[n][C:1080-C]),np.float32([[s*fx,0,X/2-960*s*fx],[0,s,H/2-(540-C)*s]]),(X,H),flags=cv2.INTER_CUBIC,borderMode=cv2.BORDER_REPLICATE)*v
    if v<1:
        l=fine(first[n],s) if n<51 else letter(t) if n>=59 else fine(first[n],s)*(59-n)/9+letter(t)*(n-50)/9; o[:,:,2]+=l*(1-v)
    o=np.clip(o,0,255).round().astype('uint8')
    if test: cv2.imwrite(f'/tmp/nf/t_{which}_{n}.png',o)
    else: w.stdin.write(o.tobytes())
if not test: w.stdin.close(); w.wait(); print('done',which)
