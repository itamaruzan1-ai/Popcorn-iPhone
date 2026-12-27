"""The table that turns Dolby Vision's own colors (profile 5, IPT-PQ-c2) into ordinary ones, for the floating window.
The constants are of the published format (SMPTE ST 2084, BT.2020, the fixed matrices of profile 5). Every picture is squeezed first
(A for the light, B for the colors), so that passing through the usual YCbCr to RGB conversion loses nothing."""
import numpy as np,sys
A,Bc=.6,.2; N=int(sys.argv[1]) if len(sys.argv)>1 else 49; Kr,Kb=.2627,.0593; Kg=1-Kr-Kb
m1,m2,c1,c2,c3=2610/16384,2523/32,3424/4096,2413/128,2392/128
eotf=lambda e:10000*np.power(np.maximum(np.power(np.clip(e,0,1),1/m2)-c1,0)/(c2-c3*np.power(np.clip(e,0,1),1/m2)),1/m1)
def pq(l): y=np.power(np.clip(l,0,1e4)/1e4,m1); return np.power((c1+c2*y)/(1+c3*y),m2)
IPT=np.array([[8192,799,1681],[8192,-933,1091],[8192,267,-5545]])/8192
MIX=np.array([[17081,-349,-349],[-349,17081,-349],[-349,-349,17081]])/16384
RGB=np.array([[3.06441879,-2.16597676,.10155818],[-.65612108,1.78554118,-.12943749],[.01736321,-.04725154,1.03004253]])
T709=np.array([[1.6605,-.5876,-.0728],[-.1246,1.1329,-.0083],[-.0182,-.1006,1.1187]])
def light(ipt):                 # ipt: light, and two colors around 0 → BT.2020 in nits
    return eotf(ipt@IPT.T)@MIX.T@RGB.T
def shown(l):                   # nits → what an ordinary screen gets
    c=np.maximum(l,0)@T709.T/203; Y=np.maximum(c@[.2126,.7152,.0722],1e-9)[...,None]
    low=c.min(-1,keepdims=True); s=np.where(low<0,Y/np.maximum(Y-low,1e-9),1); c=np.maximum(Y+(c-Y)*s,0)
    p=np.maximum(c.max(-1,keepdims=True),1e-9); k=.55; x=(p-k)/(1-k); top=(10-k)/(1-k); q=np.where(p<=k,p,k+(1-k)*np.minimum(x/(1+x)*(1+top)/top,1))
    return np.clip(c*q/p,0,1)**(1/2.2)
if __name__=='__main__':
    g=np.linspace(0,1,N); b,gg,r=np.meshgrid(g,g,g,indexing='ij'); R,G,B=r.ravel(),gg.ravel(),b.ravel()
    Y=Kr*R+Kg*G+Kb*B; Cb=(B-Y)/(2*(1-Kb)); Cr=(R-Y)/(2*(1-Kr))
    o=shown(light(np.stack([np.clip((Y-.5)/A+.5,0,1),np.clip(Cb/Bc,-.5,.5),np.clip(Cr/Bc,-.5,.5)],-1)))
    with open('/home/claude/popcorn-iphone/App/Tables/dolby.cube','w') as f: f.write(f'LUT_3D_SIZE {N}\n'+''.join('%.4g %.4g %.4g\n'%tuple(x) for x in o))
