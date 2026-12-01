"""Replays historical bytes through the compiled offline CLI; never uses ICC."""
from pathlib import Path
import subprocess,json,sys,hashlib
repo=Path(__file__).resolve().parents[3]
binary=Path(sys.argv[1]);out=Path(sys.argv[2]);out.mkdir(parents=True,exist_ok=False)
old=repo/'Docs/GH7_TETHER_M1_2026-10-13/first-round-2026-10-13/device-evidence/experiment/frame-0-9706.bin'
paths=[old]+[repo/f'Docs/GH7_TETHER_M1_2026-10-14/fourth-round-bounded/device-evidence/experiment/attempt-{i}-inData.bin' for i in range(1,9)]
rows=[]
for i,p in enumerate(paths):
    destination=out/f'packet-{i}'
    result=subprocess.run([str(binary),'--replay',str(p),str(destination)],capture_output=True,text=True,check=True)
    d=json.loads((destination/'parse.json').read_text());assert (d['receivedByteCount'],d['imageOffset'],d['declaredSize'],d['imageByteCount'])==(308,308,12,0)
    rows.append({'path':str(p),'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'status':d['status'],'failureReason':d['failureReason'],'imageBytes':d['imageByteCount'],'result':result.stdout.strip()})
(out/'summary.json').write_text(json.dumps({'origin':'HISTORICAL_OFFLINE_REPLAY_NOT_MAC_CAMERA_TEST','packets':rows,'hardwareRequests':0},ensure_ascii=False,indent=2)+'\n')
print('PASS: 9 retained raw packets through exact shared parser; all metadata-only 0B. Hardware requests=0.')
