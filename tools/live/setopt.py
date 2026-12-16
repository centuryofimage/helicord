import json,os,sys
p=os.environ["APPDATA"]+"/woycord/settings.json"; d=json.load(open(p,encoding="utf-8"))
for a in sys.argv[1:]:
    n,k,v=a.split(":"); d["plugins"].setdefault(n,{})[k]=json.loads(v)
json.dump(d,open(p,"w",encoding="utf-8",newline=""),indent=2)
