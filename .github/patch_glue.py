"""Puts corsBlocked of libmpv-scripts wip/r38-web in the glue of an older Build."""
import sys
p=sys.argv[1]; s=open(p).read()
def one(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a); s=s.replace(a,b)
i=s.index('async corsBlocked(url,signal){'); j=s.index('fetchError(url,err,same,blocked){',i)
s=s[:i]+'''async corsBlocked(url,headers,signal){const init={redirect:"follow",cache:"no-store",signal};try{MakWebio.discard(await fetch(url,{...init,mode:"no-cors",credentials:"omit"}))}catch(err){return false}try{MakWebio.discard(await fetch(url,{...init,headers,credentials:"same-origin"}));return false}catch(err){return true}},'''+s[j:]
one('MakWebio.corsBlocked(url,ctrl.signal)','MakWebio.corsBlocked(url,MakWebio.buildHeaders(headerText,same,{off:0,end:1,dropExtra:e.dropExtra}).headers,ctrl.signal)')
open(p,'w').write(s)
