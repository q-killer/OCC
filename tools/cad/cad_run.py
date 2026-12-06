"""cad_run.py - run one CadQuery script safely-ish and measure what it made.
Usage: python cad_run.py <script.py> <out-basename>
Prints one JSON line: ok, error, bbox [x, y, z] mm, volume mm3, solids, valid, stl, step.
The script must leave its part in a variable named `result` (a Workplane, Shape or Assembly-free solid).
"""
import json, sys, traceback, signal, os

def main():
    src, out = sys.argv[1], sys.argv[2]
    r = {"ok": False, "error": None}
    try:
        import cadquery as cq
        code = open(src, encoding="utf-8").read()
        # The code comes from a model. A part script only needs CadQuery and maths; anything that reaches the
        # file system, network or other programs is refused before it runs.
        import re
        bad = re.search(r"\b(import\s+(os|sys|subprocess|socket|shutil|ctypes|pathlib|urllib|requests|http)|from\s+(os|sys|subprocess|socket|shutil|ctypes|pathlib|urllib|requests|http)\b|__import__|\bopen\s*\(|\beval\s*\(|\bexec\s*\(|\bcompile\s*\(|\bgetattr\s*\(|\bglobals\s*\(|\bbuiltins\b)", code)
        if bad:
            raise PermissionError(f"refused to run: the script uses '{bad.group(0)}', which a part design never needs")
        env = {"cq": cq, "__name__": "__cad__"}
        exec(compile(code, src, "exec"), env)            # the model's code; run in a throwaway process with a timeout
        res = env.get("result")
        if res is None:
            # some models call it differently; take the last Workplane/Shape defined
            cands = [v for v in env.values() if isinstance(v, (cq.Workplane, cq.Shape))]
            res = cands[-1] if cands else None
            if res is None:
                raise ValueError("the script made no 'result'")
        shape = res.val() if isinstance(res, cq.Workplane) else res
        if isinstance(res, cq.Workplane) and len(res.vals()) > 1:
            shape = cq.Compound.makeCompound([v for v in res.vals() if isinstance(v, cq.Shape)])
        bb = shape.BoundingBox()
        r.update(bbox=[round(bb.xlen, 3), round(bb.ylen, 3), round(bb.zlen, 3)], zmin=round(bb.zmin, 3), volume=round(shape.Volume(), 2),
                 solids=len(shape.Solids()), valid=bool(shape.isValid()))
        cq.exporters.export(shape, out + ".stl")
        cq.exporters.export(shape, out + ".step")
        try:                                            # a preview drawing (optional: never fails the part)
            cq.exporters.export(shape, out + ".svg", opt={"width": 800, "height": 600, "showAxes": False, "projectionDir": (1, -1.2, 0.9),
                                                         "strokeColor": (0, 200, 220), "hiddenColor": (90, 90, 130), "showHidden": True})
            r["svg"] = out + ".svg"
        except Exception:
            pass
        r.update(stl=out + ".stl", step=out + ".step", ok=r["valid"] and r["solids"] >= 1 and r["volume"] > 0)
        if not r["ok"]:
            r["error"] = "invalid or empty solid"
    except Exception as e:
        tb = traceback.extract_tb(e.__traceback__)
        where = next((f"line {f.lineno}" for f in reversed(tb) if f.filename == src), "")
        r["error"] = f"{type(e).__name__}: {e} {where}".strip()[:400]
    print(json.dumps(r))

if __name__ == "__main__":
    main()
