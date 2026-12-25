#!/usr/bin/env python3
"""RUN=out/x python3 pnr/66_all_checks.py [job ...] : every check of the filled layout, as many at a time as the memory allows. Results in $RUN/checks.txt, every line has to say clean / ok.
Same rules as 61_drc_parts.sh + 62 + 63, but the slowest part is cut in three (offgrid | angle | forbidden, pin and the maximal rule set), which do not depend on each other.
A job starts when its expected peak fits into the free memory next to what the running ones may still take; if memory gets short the youngest job is stopped, and repeated later with a higher estimate.
At the end the names of all rules that ran are compared with those of REF (an older run of the complete set)."""
import os, sys, re, glob, time, subprocess, signal
os.chdir('/foss/designs/adv3-asic'); RUN = os.environ['RUN']; GDS = f'{RUN}/chip_fill2.gds'; REF = os.environ.get('REF', 'out/s11_c564'); RD = '/foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/drc/rule_decks'
T = {'metal': 'metal1 metaln', 'mfill': 'metalnfiller', 'via': 'via1 vian', 'top': 'topvia1 topmetal1 topmetal1filler topvia2 topmetal2 topmetal2filler passiv sealring mim copperpillar pad solderbump metalslits lbe',
     'afill': 'activfiller', 'pfill': 'gatpolyfiller', 'active': 'nwell pwellblock nbulay activ thickgateox', 'poly': 'gatpoly psd cont contbar', 'bulk': 'npnsubstratetie schottkydiode latchup', 'offgrid': 'offgrid', 'angle': 'angle'}
have = sorted(' '.join(T.values()).split()); want = sorted('_'.join(os.path.basename(f)[:-4].split('_')[2:]) for d in ('feol', 'beol', 'geometry') for f in glob.glob(f'{RD}/{d}/*.drc'))
assert have == want, ('table lists differ from the PDK', set(have) ^ set(want))
drc = lambda n, a: f'DRCDIR=drc_{n} GDS={GDS} ANT= MP=1 bash pnr/60_drc.sh {a} --density_thr={3 if n in ("pfill", "afill", "mfill") else 5}'     # the filler decks need 5-6.5 GB with 5 threads
# name: (expected peak in MB, command, text that a good result contains), longest first
J = {'maximal': (3400, drc('maximal', '--no_feol --no_beol --no_offgrid --no_angle')), 'ant_m': (6000, f'PARTS=m DRCDIR=drc_antm GDS={GDS} bash pnr/62_antenna.sh'), 'lvs': (4400, 'bash pnr/70_lvs.sh'),
     'ant_v': (2800, f'PARTS=v DRCDIR=drc_antv GDS={GDS} bash pnr/62_antenna.sh'), 'density': (2600, f'GDS={GDS} bash pnr/63_density.sh'), 'angle': (4900, 0), 'offgrid': (2100, 0), 'metal': (3700, 0), 'active': (3600, 0),
     'eq': (2500, f'RTL=1 CHIP={RUN}/chip.v bash eq/run.sh'), 'pfill': (3500, 0), 'mfill': (3500, 0), 'afill': (3500, 0), 'poly': (2000, 0), 'bulk': (2400, 0), 'via': (1800, 0), 'top': (1800, 0)}
J = {k: [n, c or drc(k, ' '.join('--table=' + t for t in T[k].split()))] for k, (n, c) in J.items() if not sys.argv[1:] or k in sys.argv[1:]}
free = lambda: int(re.search(r'MemAvailable:\s+(\d+)', open('/proc/meminfo').read())[1]) // 1024
def rss():                                      # MB per session (every job is a session of its own)
    r = {}
    for p in glob.glob('/proc/[0-9]*'):
        try: s = open(p + '/stat').read().rsplit(')', 1)[1].split(); r[int(s[3])] = r.get(int(s[3]), 0) + int(s[21]) * 4 // 1024
        except OSError: pass
    return r
t0 = time.time(); out = open(f'{RUN}/checks.txt', 'a'); os.makedirs(f'{RUN}/chk', exist_ok=True)
def say(x): x = f'{time.strftime("%H:%M")} {x}'; print(x, flush=True); out.write(x + '\n'); out.flush()
say(f'{GDS} {subprocess.run(["md5sum", GDS], capture_output=True, text=True).stdout[:32]}'); q = list(J); run = {}; bad = []
while q or run:
    m = rss(); f = free()
    for k in list(run):
        p, s, pk = run[k]; run[k][2] = pk = max(pk, m.get(p.pid, 0))
        if p.poll() is not None:
            del run[k]; o = open(f'{RUN}/chk/{k}.txt').read(); l = [x for x in o.split('\n') if re.search(r'clean|NOT FINISHED|NOT CLEAN|items|lvs top', x)]; good = 'clean' in o and not re.search('NOT FINISHED|NOT CLEAN|NO RESULT', o)
            say(f'{k}: {"" if good else "NOT CLEAN "}{" | ".join(l)[-260:]} ({time.time() - s:.0f} s, peak {pk} MB)')
            if not good: bad.append(k)
    if f < 260 and run:
        k = max(run, key=lambda k: run[k][1]); p, s, pk = run.pop(k); os.killpg(p.pid, signal.SIGKILL); p.wait(); J[k][0] = min(max(J[k][0], pk) + 700, 6000); q.append(k); say(f'{k} stopped, only {f} MB left (it had {m.get(p.pid, 0)}), again later'); time.sleep(4); continue
    room = f - 300 - sum(max(0, J[k][0] - m.get(run[k][0].pid, 0)) for k in run)
    for k in q:
        if J[k][0] <= room or not run and J[k][0] <= f + 200:
            p = subprocess.Popen(['nice', '-n', '10', 'bash', '-c', 'echo 900 > /proc/self/oom_score_adj; ' + J[k][1]], stdout=open(f'{RUN}/chk/{k}.txt', 'w'), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True); run[k] = [p, time.time(), 0]; q.remove(k); break
    time.sleep(2)
for k in os.environ.get('ADOPT', '').split():       # results of jobs that an earlier, stopped scheduler had started
    o = open(f'{RUN}/chk/{k}.txt').read(); good = 'clean' in o and not re.search('NOT FINISHED|NOT CLEAN|NO RESULT', o); say(f'{k}: {"" if good else "NOT CLEAN "}' + ' | '.join(x for x in o.split('\n') if 'clean' in x or 'exit' in x)[-200:]); bad += [] if good else [k]
def rules(d): return {r for f in glob.glob(d + '/drc_*/chip_fill*.log') + glob.glob(d + '/drc_ant*/ant_[mv].log') for r in re.findall(r'Executing rule (\S+)', open(f, errors='ignore').read())}
if not sys.argv[1:] or 'cmp' in sys.argv: a, b = rules(RUN), rules(REF); say(f'rule names that ran: {len(a)}, in {REF}: {len(b)}, missing here: {sorted(b - a)[:9]}{"" if b - a else " ok"}')
say(f'finished in {time.time() - t0:.0f} s, ' + ('not clean: ' + ' '.join(bad) if bad else 'all clean'))
