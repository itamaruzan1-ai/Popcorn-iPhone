"""Netflix for the phone. The letter comes from the sharp 24-a-second film, drawn from its brightness (the color is stored at half the detail),
and moves on all 60; the beams come from the 60-a-second one, in the same red."""
import cv2,numpy as np,subprocess as sp,sys
U='/mnt/user-data/uploads/'; S60=U+'c6a1970d-Netflix_Intro_4K_60_FPS_2.mp4'; S24=U+'a2cc83ba-netflix_logo_intro_1080p.mp4'; W,H,s,N,C=1290,2796,1.5,258,16
def read(f,fmt,mat,size,n):
    r=sp.Popen(['ffmpeg','-v','error','-i',f,'-vf',f'scale=in_color_matrix={mat}:in_range=tv:out_range={"tv" if fmt=="gray" else "pc"},format={fmt}','-f','rawvideo','-'],stdout=sp.PIPE); L=[]
    while len(L)<n:
        d=r.stdout.read(size)
        if len(d)<size: break
        L.append(np.frombuffer(d,'uint8').reshape(1080,1920,-1).squeeze())
    r.kill(); return L
A=read(S60,'bgr24','bt601',1920*1080*3,N); B=read(S24,'bgr24','bt709',1920*1080*3,60)
r=sp.run(['ffmpeg','-v','error','-i',S24,'-frames:v','60','-vf','extractplanes=y','-pix_fmt','gray','-f','rawvideo','-'],capture_output=True).stdout; Y=[np.frombuffer(r[i*2073600:(i+1)*2073600],'uint8').reshape(1080,1920) for i in range(60)]
print('red 60:',A[56][540,900:905].tolist()[0],'24:',B[18][540,900].tolist(),'Y',Y[18][540,900],Y[18][540,955],'diag',A[56][540,955].tolist(),B[18][540,955].tolist())
def box(g):
    m=g[:,:,2]>45; x=np.where(m.any(0))[0]; y=np.where(m.any(1))[0]; return (x[-1]-x[0],y[-1]-y[0]) if len(x) else (0,0)
a=np.array([box(g) for g in A[:150]],float); b=np.array([box(g) for g in B],float)
sm=lambda v:np.convolve(np.pad(v,3,'edge'),np.ones(7)/7,'valid')
ha,hb=a[:,1].copy(),b[:,1].copy()
ts=[]
for n in range(75,132):       # while it grows: the same height at what moment of the other film
    k=np.where(np.diff(np.sign(sm(hb)[24:54]-sm(ha)[n])))[0]
    if len(k): k=k[0]+24; q=sm(hb); ts.append((n/60,(k+(sm(ha)[n]-q[k])/(q[k+1]-q[k]))/24))
ts=np.array(ts); p=np.polyfit(ts[:,0],ts[:,1],1); print('time map',p,'rms',np.std(ts[:,1]-np.polyval(p,ts[:,0])))
f=lambda v:next(i for i in range(len(v)) if v[i]>30); print('first light',f(ha)/60,f(hb)/24,'full height',next(i for i in range(150) if ha[i]>360)/60,next(i for i in range(60) if hb[i]>360)/24,'full width',next(i for i in range(150) if a[i,0]>200)/60,next(i for i in range(60) if b[i,0]>200)/24)
np.savez('/tmp/i/nf.npz',a=a,b=b,p=p)
if len(sys.argv)<2: sys.exit()
P=np.load('/tmp/i/nf.npz')['p']; cv2.setNumThreads(2)
# the letter's red out of its brightness: 0.2126 of it
red=[np.clip((y.astype(np.float32)-16)/219/.2126*255,0,255) for y in Y]
hb=sm(b[:,1]); wb=np.maximum(hb,1); wb[:9]=wb[9]
ha=sm(a[:,1])
def crisp(g):
    # what is between two flat colors is pulled to the nearer one, so the edge is one step wide on the phone too
    e=cv2.GaussianBlur(g,(0,0),.9); m=np.hypot(cv2.Sobel(e,cv2.CV_32F,1,0,ksize=3),cv2.Sobel(e,cv2.CV_32F,0,1,ksize=3)); m=cv2.GaussianBlur(np.minimum(m,160),(0,0),1.6)
    dx,dy=cv2.Sobel(m,cv2.CV_32F,1,0,ksize=3),cv2.Sobel(m,cv2.CV_32F,0,1,ksize=3); k=.022
    yy,xx=np.mgrid[0:g.shape[0],0:g.shape[1]].astype(np.float32)
    return cv2.remap(g,xx-np.clip(dx*k,-1.6,1.6),yy-np.clip(dy*k,-1.6,1.6),cv2.INTER_CUBIC)
Q=(900,1100)          # the part of the screen where the letter is
r=sp.run(['ffmpeg','-v','error','-i',S60,'-frames:v','62','-vf','extractplanes=y','-pix_fmt','gray','-f','rawvideo','-'],capture_output=True).stdout
first=[np.clip((np.frombuffer(r[i*2073600:(i+1)*2073600],'uint8').reshape(1080,1920).astype(np.float32)-16)/219/.299*255,0,255) for i in range(62)]
level=lambda g:np.clip((g-6)*255/249,0,241)
def folding(n):         # while it folds itself up: the 60 real pictures, by the same way
    g=cv2.warpAffine(first[n],np.float32([[s,0,Q[0]/2-960*s],[0,s,Q[1]/2-540*s]]),Q,flags=cv2.INTER_CUBIC); return level(crisp(crisp(np.clip(g,0,255))))
def letter(t):
    q=max(0,P[0]*t+P[1])*24; i=int(q); u=q-i; i=min(i,58); size=np.interp(q,np.arange(len(wb)),wb); out=None
    for j,v in((i,1-u),(i+1,u)):
        if v<.02: continue
        z=s*size/wb[j]; g=cv2.warpAffine(red[j].astype(np.float32),np.float32([[z,0,Q[0]/2-960*z],[0,z,Q[1]/2-540*z]]),Q,flags=cv2.INTER_CUBIC)
        out=g*v if out is None else out+g*v
    g=crisp(np.clip(out,0,255).astype(np.float32)); return level(g)
w=sp.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','bgr24','-s',f'{W}x{H}','-r','60','-i','-','-i',S60,'-map','0:v','-map','1:a','-t',str(N/60),'-af',f'volume=-5.6dB,alimiter=limit=0.84:level=false,afade=t=out:st={N/60-.35}:d=0.35','-vf','scale=out_color_matrix=bt709:out_range=tv,format=yuv420p','-c:v','libx264','-preset','slow','-crf','14','-maxrate','28M','-bufsize','28M','-profile:v','high','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-c:a','aac','-b:a','192k','-ar','48000','-movflags','+faststart','/tmp/Netflix.mp4'],stdin=sp.PIPE)
F,T=1.72,1.95          # between these the letter hands over to the beams' film
x0,y0=(W-Q[0])//2,(H-Q[1])//2
for n in range(N):
    t=n/60; v=min(1,max(0,(t-F)/(T-F)))
    o=np.zeros((H,W,3),'uint8') if v==0 else cv2.warpAffine(A[n][C:1080-C],np.float32([[s,0,W/2-960*s],[0,s,H/2-(540-C)*s]]),(W,H),flags=cv2.INTER_CUBIC,borderMode=cv2.BORDER_REPLICATE)
    if v<1:
        l=np.zeros((H,W,3),'uint8'); l[y0:y0+Q[1],x0:x0+Q[0],2]=(folding(n) if n<51 else letter(t) if n>=59 else folding(n)*(59-n)/9+letter(t)*(n-50)/9).round(); o=l if v==0 else cv2.addWeighted(o,v,l,1-v,0)
    w.stdin.write(o.tobytes())
w.stdin.close(); w.wait()
