"""Run in a fresh, isolated profile, as the desktop user. Python 3.10+."""
import base64, io, json, os, re, subprocess, time, urllib.request, zipfile
from pathlib import Path


MAX=6*1024*1024
WIN=os.name=='nt'
OS='windows' if WIN else 'linux'
HOME=Path.home()
ROOTS={'Docs':HOME/'Documents'/'Meu PC','Desk':HOME/'Desktop'/'Meu PC'}
LIVELY=HOME/'AppData'/'Local'/'Lively Wallpaper'
CONFIG={'Settings.json','WallpaperLayout.json'}
EXT=set('txt md pdf csv docx xlsx pptx odt ods odp png jpg jpeg webp gif bmp mp4 webm mp3 wav json'.split())
def safe(n):
    parts=n.split('/')
    if len(parts)<2 or len(parts)>14 or len(n)>220: return False
    if any(not x or x in ('.','..') or x.endswith((' ','.')) or re.search(r'[<>:"\\|?*\x00-\x1f]',x) or re.match(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)',x,re.I) for x in parts):return False
    if parts[0]=='Lively':return WIN and len(parts)==2 and parts[1] in CONFIG
    return parts[0] in ROOTS and Path(n).suffix[1:].lower() in EXT
def linked(p):
    return p.is_symlink() or (p.exists() and getattr(p.stat(),'st_file_attributes',0)&1024)
def check(p):
    for d in [p,*p.parents]:
        if linked(d):raise ValueError('link')
def collect():
    out={}
    def add(n,p):
        check(p)
        if not safe(n) or not p.is_file() or p.stat().st_nlink>1:raise ValueError('tipo ou link')
        if p.stat().st_size>MAX:raise ValueError('tamanho')
        with p.open('rb') as f:out[n]=f.read(MAX+1)
        if len(out)>256 or sum(map(len,out.values()))>MAX:raise ValueError('limite')
    for k,d in ROOTS.items():
        check(d);d.mkdir(parents=True,exist_ok=True)
        def fail(e):raise e
        for base,dirs,files in os.walk(d,onerror=fail):
            for sub in dirs:check(Path(base)/sub)
            for f in files:
                if f.lower() in ('desktop.ini','thumbs.db','.ds_store'):continue
                p=Path(base)/f
                add(k+'/'+p.relative_to(d).as_posix(),p)
    if WIN:
        for f in CONFIG:
            if (LIVELY/f).exists():add('Lively/'+f,LIVELY/f)
    return out
def pack(files):
    b=io.BytesIO()
    with zipfile.ZipFile(b,'w',compression=zipfile.ZIP_DEFLATED) as z:
        for n in sorted(files):
            if not safe(n):raise ValueError('path')
            z.writestr(zipfile.ZipInfo(n),files[n],compress_type=zipfile.ZIP_DEFLATED)
    if b.tell()>MAX:raise ValueError('zip')
    return b.getvalue()
def unpack(raw):
    if len(raw)>MAX:raise ValueError('zip')
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        items=z.infolist()
        if not items or len(items)>256 or sum(i.file_size for i in items)>MAX:raise ValueError('limit')
        files={}
        for i in items:
            if not safe(i.filename) or i.filename.lower() in files:raise ValueError('path')
            files[i.filename.lower()]=(i.filename,z.read(i))
        return dict(files.values())
def restore(files):
    plan=[]
    for n,data in files.items():
        if not safe(n):raise ValueError('path')
        k,rel=n.split('/',1)
        p=(LIVELY if k=='Lively' else ROOTS[k])/rel
        check(p)
        if p.exists():
            if p.stat().st_size!=len(data) or p.read_bytes()!=data:raise FileExistsError('conflito')
        else:plan.append((p,data))
    for p,data in plan:
        p.parent.mkdir(parents=True,exist_ok=True)
        check(p)
        with p.open('xb') as f:f.write(data)
def wallpaper():
    if not WIN:return
    p=ROOTS['Docs']/'wallpaper.jpg'
    if p.is_file():
        import ctypes
        check(p)
        ctypes.windll.user32.SystemParametersInfoW(20,0,str(p),3)
class Direct(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw):return None
def rpc(op,rev=None,blob=None):
    args=dict(p_id=os.environ['PC_ID'],p_secret=os.environ['SECRET'],p_op=op,p_rev=rev)
    if blob is not None:args['p_data']=base64.b64encode(blob).decode()
    key=os.environ['KEY']
    req=urllib.request.Request('https://hnmhyyhsfvvhhkmpgfuf.supabase.co/rest/v1/rpc/meu_agente',json.dumps(args).encode(),{'Content-Type':'application/json','apikey':key})
    with urllib.request.build_opener(Direct()).open(req,timeout=30) as resp:return json.load(resp)
def apps():
    # Only allow explicitly named packages approved for this image. No shell.
    if not WIN or os.environ.get('MEU_PC_APPS')!='1':return
    p=ROOTS['Docs']/'programas.txt'
    if not p.is_file():return
    check(p)
    allowed={'vlc':'VideoLAN.VLC','7zip':'7zip.7zip','notepad++':'Notepad++.Notepad++'}
    names=set(p.read_text(encoding='utf-8-sig').lower().splitlines())
    for name,package in allowed.items():
        if name not in names:continue
        try:
            env={k:v for k,v in os.environ.items() if k.upper() not in ('SECRET','KEY','PC_ID')}
            result=subprocess.run([str(HOME/'AppData/Local/Microsoft/WindowsApps/winget.exe'),'install','--id',package,'--exact','--source','winget','--silent','--disable-interactivity'],env=env,timeout=120)
            if result.returncode:print('Não instalado:',name)
        except (OSError,subprocess.TimeoutExpired):print('Não instalado:',name)
def run():
    info=rpc('load')
    if not info.get('enabled'):return
    if info['os']!=OS:raise ValueError('os')
    rev=info['rev']
    try:
        raw=base64.b64decode(info['data']) if info['data'] else None
        if rev and not raw:raise ValueError('missing')
        if raw:restore(unpack(raw))
        collect()
        wallpaper()
        rpc('ready',rev)
    except Exception:
        rpc('error',rev);raise
    apps()
    last=raw
    while True:
        try:
            files=collect()
            if not files and last:raise ValueError('pasta vazia')
            if files:
                new=pack(files)
                if last!=new:
                    rev=rpc('save',rev,new)['rev']
                    last=new
        except Exception as err:
            print('Backup pendente',type(err).__name__,flush=True)
            try:rpc('error',rev)
            except Exception:pass
        time.sleep(60)
if __name__=='__main__':run()
