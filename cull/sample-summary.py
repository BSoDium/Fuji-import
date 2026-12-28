# Summarises a `sample` file: the main thread's heaviest call path and its self time per symbol. Used by perf.sh and perf-select.sh.
import re, sys
lines = open(sys.argv[1], errors="replace").read().split("\n")
start = next((i for i, l in enumerate(lines) if "main-thread" in l or "Thread_" in l and "DispatchQueue_1" in l), None)
if start is None:
    print("no main thread; sample head:"); print("\n".join(lines[:40])); sys.exit()
total = int(re.search(r"^\s*(\d+)", lines[start]).group(1))
out = []
for l in lines[start:start + 6000]:
    if l.startswith("    Thread_") and out: break
    m = re.match(r"^([ +!:|]*)(\d+) (.*)", l)
    if m and int(m.group(2)) >= total * 0.04 and len(m.group(1)) < 60: out.append(re.sub(r"\s+\(in [^)]*\).*", "", l)[:190])
print("main thread samples:", total); print("\n".join(out[:90]))
# Where the main thread's own time goes: self time per symbol (a line's count less its children's), biggest first,
# with the image each symbol is in.
nodes = []   # (depth, count, name)
for l in lines[start:]:
    if l.startswith("    Thread_") and l is not lines[start]: break
    m = re.match(r"^([ +!:|]*)(\d+) (.*)", l)
    if m: nodes.append((len(m.group(1)), int(m.group(2)), m.group(3)))
selfc = {}
for i, (d, c, n) in enumerate(nodes):
    kids, j = 0, i + 1
    while j < len(nodes) and nodes[j][0] > d:
        if nodes[j][0] == d + 2: kids += nodes[j][1]
        j += 1
    if c - kids > 0: selfc[n] = selfc.get(n, 0) + c - kids
print("--- main thread self time")
for k, v in sorted(selfc.items(), key=lambda kv: -kv[1])[:40]: print(v, k[:190])
# The deepest chain: from each node with >= 3% down, the heaviest child, to show what the update is made of.
print("--- heaviest path")
i = 0
while i < len(nodes):
    d, c, n = nodes[i]
    if c >= total * 0.03: print(" " * ((d - 6) // 2) + str(c), re.sub(r"\s+\(in ", " (in ", n)[:150])
    i += 1
