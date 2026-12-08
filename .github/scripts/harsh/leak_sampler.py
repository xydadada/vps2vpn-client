# Samples the app's process memory and its Dart VM heap every 30 s; at each
# phase change, a full GC allocation profile (top classes) is written.
import csv, ctypes, ctypes.wintypes as wt, json, os, sys, time
import websocket

out, pid = sys.argv[1], int(sys.argv[2])

class PMC(ctypes.Structure):
    _fields_ = [('cb', wt.DWORD), ('PageFaultCount', wt.DWORD),
                ('PeakWorkingSetSize', ctypes.c_size_t), ('WorkingSetSize', ctypes.c_size_t),
                ('QuotaPeakPagedPoolUsage', ctypes.c_size_t), ('QuotaPagedPoolUsage', ctypes.c_size_t),
                ('QuotaPeakNonPagedPoolUsage', ctypes.c_size_t), ('QuotaNonPagedPoolUsage', ctypes.c_size_t),
                ('PagefileUsage', ctypes.c_size_t), ('PeakPagefileUsage', ctypes.c_size_t),
                ('PrivateUsage', ctypes.c_size_t)]
k32 = ctypes.windll.kernel32
psapi = ctypes.windll.psapi
h = k32.OpenProcess(0x1000 | 0x0010, False, pid)

def proc_mem():
    c = PMC(); c.cb = ctypes.sizeof(PMC)
    psapi.GetProcessMemoryInfo(h, ctypes.byref(c), c.cb)
    hc = wt.DWORD(); k32.GetProcessHandleCount(h, ctypes.byref(hc))
    return c.PrivateUsage, c.WorkingSetSize, hc.value

ws = None
seq = [0]
def call(method, **params):
    seq[0] += 1
    ws.send(json.dumps({'jsonrpc': '2.0', 'id': str(seq[0]), 'method': method, 'params': params}))
    while True:
        r = json.loads(ws.recv())
        if r.get('id') == str(seq[0]):
            if 'error' in r: raise RuntimeError(r['error'])
            return r['result']

for _ in range(60):
    try:
        ws = websocket.create_connection('ws://127.0.0.1:8181/ws', timeout=60)
        break
    except Exception as e:
        time.sleep(2)
print('vm service', 'connected' if ws else 'NOT reachable', flush=True)
isos = []
if ws:
    vm = call('getVM')
    isos = [i['id'] for i in vm['isolates']]
    print('isolates', [i['name'] for i in vm['isolates']], flush=True)

def heap():
    used = cap = ext = 0
    for i in isos:
        try:
            m = call('getMemoryUsage', isolateId=i)
            used += m['heapUsage']; cap += m['heapCapacity']; ext += m['externalUsage']
        except Exception:
            pass
    return used, cap, ext

def profile(tag):
    for i in isos[:1]:
        try:
            p = call('getAllocationProfile', isolateId=i, gc=True)
        except Exception as e:
            print('profile failed', e, flush=True); return
        rows = []
        for m in p.get('members', []):
            b = m.get('bytesCurrent', 0)
            if b:
                rows.append((b, m.get('instancesCurrent', 0), m['class']['name'], m['class'].get('library', {}).get('uri', '')))
        rows.sort(reverse=True)
        with open(os.path.join(out, f'alloc-{tag}.tsv'), 'w') as f:
            for r in rows:
                f.write('%d\t%d\t%s\t%s\n' % r)

def phase():
    try:
        return open(os.path.join(out, 'phase.txt')).read().strip()
    except Exception:
        return 'start'

last = None
last_profile = 0
t0 = time.time()
with open(os.path.join(out, 'samples.csv'), 'w', newline='') as f:
    w = csv.writer(f)
    w.writerow(['t', 'phase', 'privateMB', 'workingMB', 'handles', 'dartUsedMB', 'dartCapMB', 'dartExtMB'])
    while True:
        p = phase()
        if p != last or time.time() - last_profile > 1200:
            if ws: profile(f'{int(time.time() - t0):05d}-{p}')
            last = p
            last_profile = time.time()
        try:
            pv, wsz, hc = proc_mem()
        except Exception:
            break
        u, c, e = heap() if ws else (0, 0, 0)
        mb = lambda x: round(x / 1048576, 1)
        w.writerow([int(time.time() - t0), p, mb(pv), mb(wsz), hc, mb(u), mb(c), mb(e)])
        f.flush()
        if p == 'done':
            break
        time.sleep(60)
