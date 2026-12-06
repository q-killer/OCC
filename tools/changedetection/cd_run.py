"""cd_run.py - start changedetection.io from the kit's own folder (tools/changedetection/site-packages).

    python -I cd_run.py <site-packages folder> -d <datastore> -h 127.0.0.1 -p 0 ... -b

Its packages live apart from the rest of the kit's Python so their pinned versions (apprise, cryptography ...)
can't clash with OpenAdapt's. The kit's Windows Python is the embeddable build, which ignores PYTHONPATH,
so the folder is put on the path here instead.
A watch's options can be given as  -u0 @options.json  (read from the file), so no JSON has to survive
Windows PowerShell's command-line quoting.
The __main__ guard matters: changedetection.io uses 'spawn' processes, and each one re-imports this file.
"""
import re
import sys

if __name__ == '__main__':
    sys.path.insert(0, sys.argv[1])
    args = sys.argv[2:]
    for i in range(1, len(args)):
        if re.fullmatch(r'-u\d+', args[i - 1]) and args[i].startswith('@'):
            with open(args[i][1:], encoding='utf-8') as f:
                args[i] = f.read()
    sys.argv = ['changedetection.io'] + args
    from changedetectionio import main
    sys.exit(main())
