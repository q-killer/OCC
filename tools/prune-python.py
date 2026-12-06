"""prune-python.py - take what the old engines left behind out of the kit's Python (v7.0 and older carried the browser
teaching engine, Windows-MCP and its screen reader: about 1 GB of packages the kit no longer uses).

Only packages on the list below are removed, and only while nothing else still installed needs them: whatever the
add-ons use (part design, the game demo, notices) stays. Run it with the kit's Python:
    python prune-python.py            list what would go, then remove it
    python prune-python.py --dry-run  only list
"""
import importlib.metadata as md
import json
import os
import re
import subprocess
import sys

# What openadapt-flow, Windows-MCP, fastmcp/mcp, Playwright and RapidOCR brought in.
OLD = """openadapt-flow openadapt-types openadapt-capture openadapt-privacy windows-mcp fastmcp mcp playwright pyee greenlet
rapidocr-onnxruntime rapidocr onnxruntime opencv-python opencv-python-headless pyclipper shapely flatbuffers protobuf
coloredlogs humanfriendly pyreadline3 sympy mpmath numba llvmlite pydantic pydantic-core pydantic-settings annotated-types
typing-inspection httpx httpcore h11 anyio sniffio sse-starlette starlette uvicorn websockets httpx-sse python-multipart
python-dotenv jsonschema jsonschema-specifications referencing rpds-py posthog backoff monotonic distro rich
markdown-it-py mdurl pygments typer shellingham cyclopts docstring-parser exceptiongroup openapi-pydantic
openapi-core authlib pyperclip pyautogui pymsgbox pytweening pyscreeze pygetwindow mouseinfo pyrect comtypes
uiautomation pywin32 pywin32-ctypes psutil thefuzz rapidfuzz levenshtein markdownify beautifulsoup4 soupsieve
lxml tabulate humanize click-default-group""".split()


def norm(name):
    return re.sub(r'[-_.]+', '-', name).lower()


def requires(dist):
    out = set()
    for r in dist.requires or []:
        if 'extra ==' in r:
            continue
        m = re.match(r'\s*([A-Za-z0-9][A-Za-z0-9._-]*)', r)
        if m:
            out.add(norm(m.group(1)))
    return out


def main():
    dry = '--dry-run' in sys.argv
    old = {norm(n) for n in OLD}
    dists = {}
    for d in md.distributions():
        name = d.metadata['Name']
        if name:
            dists[norm(name)] = d
    gone = []
    while True:                                   # removing one can free what only it needed
        needed = set()
        for d in dists.values():
            needed |= requires(d)
        now = sorted(n for n in dists if n in old and n not in needed)
        if not now:
            break
        for n in now:
            gone.append(n)
            del dists[n]
    size = 0
    for n in gone:
        try:
            d = md.distribution(n)
            for f in d.files or []:
                p = d.locate_file(f)
                if os.path.isfile(p):
                    size += os.path.getsize(p)
        except Exception:
            pass
    print(json.dumps({'remove': gone, 'mb': round(size / 1048576)}))
    if dry or not gone:
        return 0
    r = subprocess.run([sys.executable, '-m', 'pip', 'uninstall', '-y', '--disable-pip-version-check'] + gone)
    return r.returncode


if __name__ == '__main__':
    sys.exit(main())
