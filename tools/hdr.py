"""Tables from the light of HDR films to an ordinary screen, for the floating window and the small previews."""
exec(open('/home/claude/popcorn-iphone/tools/dolby.py').read().split("if __name__")[0])
def hlg(e):                     # HLG signal → nits on a screen of 1000
    e=np.clip(e,0,1); a,b,c=.17883277,.28466892,.55991073
    l=np.where(e<=.5,e*e/3,(np.exp((e-c)/a)+b)/12); Y=np.maximum(l@[Kr,Kg,Kb],1e-9)[...,None]
    return 1000*l*Y**.2
if __name__=='__main__':
    g=np.linspace(0,1,N); b,gg,r=np.meshgrid(g,g,g,indexing='ij'); e=np.stack([r.ravel(),gg.ravel(),b.ravel()],-1)
    for name,l in(('pq',eotf(e)),('hlg',hlg(e))):
        with open(f'/home/claude/popcorn-iphone/App/Tables/{name}.cube','w') as f: f.write(f'LUT_3D_SIZE {N}\n'+''.join('%.4g %.4g %.4g\n'%tuple(x) for x in shown(l)))
