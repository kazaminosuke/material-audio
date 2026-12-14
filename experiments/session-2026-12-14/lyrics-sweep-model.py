import random, statistics as st
random.seed(1)
def run(new, hz=60.0, tick=16.0, n=20000):
    frame=1000/hz; errs=[]
    phase=random.random()*tick
    for k in range(n):
        anim = k*frame + random.uniform(0,1.5)          # GUI afterAnimating, small jitter
        present = (k+1)*frame                            # shown at the next vsync
        if new:
            shown = anim + frame                         # playhead + lead, sampled at afterAnimating
        else:
            last_tick = phase + tick*int((anim-phase)//tick)
            shown = last_tick                            # value from the last timer tick
        errs.append(present-shown)                       # how far the words trail the audio
    a=sorted(abs(e) for e in errs)
    return st.mean(errs), a[len(a)//2], a[int(len(a)*.95)], a[-1]
for hz in (60,120,144):
    for new in (False,True):
        m,med,p95,mx=run(new,hz)
        print(f"{hz}Hz {'new' if new else 'old'} mean {m:6.1f} median {med:5.1f} p95 {p95:5.1f} max {mx:5.1f} ms")
