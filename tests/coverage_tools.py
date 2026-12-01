"""Line coverage of tools/*.py under the unit tests, with the standard library only.

Run with: .venv/bin/python tests/coverage_tools.py
Prints the share of executable lines each tool has covered, lowest first, and the functions
no test enters. Nothing is installed: a trace function records the lines the tests run.
"""
import sys, unittest, pathlib, collections, types
root = pathlib.Path(__file__).resolve().parent.parent
tools = root / "tools"
hit = collections.defaultdict(set)
def tracer(frame, event, arg):
    f = frame.f_code.co_filename
    if not f.startswith(str(tools)):
        return None
    def local(frame, event, arg):
        if event == "line":
            hit[f].add(frame.f_lineno)
        return local
    hit[f].add(frame.f_lineno)
    return local
sys.path.insert(0, str(root)); sys.path.insert(0, str(tools))
suite = unittest.defaultTestLoader.discover(str(root / "tests"), pattern="test_*.py")
sys.settrace(tracer)
import threading; threading.settrace(tracer)
result = unittest.TextTestRunner(verbosity=0, stream=open("/dev/null", "w")).run(suite)
for t, tb in result.errors + result.failures: print("FAILED", t, tb.strip().splitlines()[-1][:200], file=sys.stderr)
sys.settrace(None)
def executable(path):
    code = compile(path.read_text(encoding="utf-8"), str(path), "exec")
    lines, stack = set(), [code]
    while stack:
        c = stack.pop()
        lines.update(l for _, _, l in c.co_lines() if l)
        stack.extend(k for k in c.co_consts if isinstance(k, types.CodeType))
    return lines
rows, tot_e, tot_h = [], 0, 0
for path in sorted(tools.glob("*.py")):
    ex = executable(path); h = hit.get(str(path), set()) & ex
    tot_e += len(ex); tot_h += len(h)
    rows.append((len(h) / max(1, len(ex)), path.name, len(h), len(ex)))
for pct, name, h, e in sorted(rows):
    print(f"{pct*100:5.1f}%  {name:20} {h}/{e}")
print(f"TOTAL {tot_h/tot_e*100:.1f}%  {tot_h}/{tot_e}   tests ok: {result.wasSuccessful()} ({result.testsRun})")
# functions never entered, per file
import ast
for path in sorted(tools.glob("*.py")):
    tree = ast.parse(path.read_text(encoding="utf-8"))
    missed = [n.name for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and not (set(range(n.lineno + 1, (n.end_lineno or n.lineno) + 1)) & hit.get(str(path), set()))]
    if missed: print(f"{path.name}: never run: {', '.join(missed[:18])}{' ...' if len(missed) > 18 else ''} ({len(missed)})")
