# antenna report -> one "diode inst/pin" line per violated pin (appended to the eco list by the caller)
import re,sys
net=pin=None; out=[]; nets=set()
for l in open(sys.argv[1]):
    if l.startswith('Net: '): net=l[5:].strip()
    elif l.startswith('  Pin: '): pin=l[7:].strip().rsplit(' (',1)
    elif 'VIOLATED' in l:
        k='diode '+pin[0].strip().replace('\\','')
        if not out or k not in out: out.append(k); nets.add(net)
print('\n'.join(out)); print(len(out),'pins on',len(nets),'nets; clock nets:',[n for n in nets if re.match(r'clk',n)],file=sys.stderr)
