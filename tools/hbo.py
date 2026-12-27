"""The owner's HBO clip for a phone that stands: the middle of it as it is, and above and below the same picture goes on, softer and softer."""
import cv2,numpy as np,subprocess as sp,sys
F='/mnt/user-data/uploads/bc4d9612-hbo_max_originals_identity_1080p.mp4'; W,H,s=1290,2796,1.5; h=int(1080*s); top=(H-h)//2
r=sp.Popen(['ffmpeg','-v','error','-i',F,'-vf','scale=in_color_matrix=bt709:in_range=tv:out_range=pc:flags=accurate_rnd+full_chroma_int,format=bgr24','-f','rawvideo','-'],stdout=sp.PIPE)
test=len(sys.argv)>1
w=None if test else sp.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','bgr24','-s',f'{W}x{H}','-r','24000/1001','-i','-','-i',F,'-map','0:v','-map','1:a','-vf','scale=out_color_matrix=bt709:out_range=tv,format=yuv420p10le','-c:v','libx265','-preset','fast','-crf','20','-x265-params','log-level=error','-tag:v','hvc1','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-c:a','aac','-b:a','192k','-ar','48000','-af','atrim=0:3.67,afade=t=out:st=2.9:d=0.75','-shortest','-movflags','+faststart','/tmp/nf/hbo-phone.mp4'],stdin=sp.PIPE)
y=np.arange(H,dtype=np.float32); out=np.maximum(np.maximum(top-y,y-(top+h-1)),0)
soft=np.clip(out/190,0,1)[:,None,None]; soft=soft*soft*(3-2*soft); far=np.clip((out-20)/250,0,1)[:,None,None]; far=far*far*(3-2*far)
rng=np.random.default_rng(1); shots=[]
n=0
while True:
    d=r.stdout.read(1920*1080*3)
    if len(d)<1920*1080*3: break
    g=np.frombuffer(d,'uint8').reshape(1080,1920,3)
    if g.mean()<1.5 and n>40: break          # its end is black
    g=cv2.copyMakeBorder(g[4:-4],4,4,0,0,cv2.BORDER_REFLECT_101)      # the last rows are darker
    f=cv2.warpAffine(g,np.float32([[s,0,W/2-960*s],[0,s,0]]),(W,h),flags=cv2.INTER_LANCZOS4)
    m=cv2.copyMakeBorder(f,top,H-h-top,0,0,cv2.BORDER_REFLECT_101).astype(np.float32)
    q=cv2.resize(m,(W//6,H//6),interpolation=cv2.INTER_AREA); b1=cv2.resize(cv2.GaussianBlur(q,(0,0),5),(W,H),interpolation=cv2.INTER_CUBIC)
    e=np.stack([cv2.GaussianBlur(x.mean(0,keepdims=True).astype(np.float32),(0,0),sigmaX=110,sigmaY=.1)[0] for x in(f[:110],f[-110:])])
    rim=np.where((np.arange(H)<H/2)[:,None,None],e[0][None],e[1][None])*(1-.5*np.clip(out/top,0,1)[:,None,None]**1.3)
    o=m*(1-soft)+b1*soft; o=o*(1-far)+rim*far; o=np.clip(o+rng.normal(0,.7,(H,W,1)),0,255).round().astype('uint8')
    if test:
        if n in (3,8,14,22,32,44,60,70): shots.append(cv2.resize(o,None,fx=.22,fy=.22,interpolation=cv2.INTER_AREA))
    else: w.stdin.write(o.tobytes())
    n+=1
for k in range(16) if not test else ():     # its last picture goes out, it isn't cut
    w.stdin.write(cv2.convertScaleAbs(o,alpha=max(0,1-(k-3)/12) if k>3 else 1).tobytes())
if test: cv2.imwrite('/tmp/nf/hbo_t.png',np.hstack(shots))
else: w.stdin.close(); w.wait(); print('done hbo',n)
