"""Carries the backup folder between test machines without touching a name. 7-Zip renames things like "CON.backup.txt" and "trailing dot.".
  ship.py pack <backup folder> <file.tar.gz> <path inside it>...
  ship.py unpack <file.tar.gz> <folder>"""
import os, shutil, sys, tarfile


def long(p):
    p = os.path.abspath(p)
    return "\\\\?\\" + p if os.name == "nt" else p


if sys.argv[1] == "pack":
    root, count = long(sys.argv[2]), 0
    with tarfile.open(sys.argv[3], "w:gz", compresslevel=1, format=tarfile.PAX_FORMAT) as t:
        def add(path, name):
            global count
            t.add(path, name, recursive=False); count += 1
            if os.path.isdir(path):
                for n in sorted(os.listdir(path)): add(path + os.sep + n, name + "/" + n)
        for rel in sys.argv[4:]:
            name = rel.replace("\\", "/"); add(root + os.sep + name.replace("/", os.sep), name)
    print("packed", count)
else:
    root, count = long(sys.argv[3]), 0
    with tarfile.open(sys.argv[2], "r|gz") as t:
        for m in t:
            p = root + os.sep + m.name.replace("/", os.sep); count += 1
            if m.isdir(): os.makedirs(p, exist_ok=True); continue
            os.makedirs(p.rpartition(os.sep)[0], exist_ok=True)
            with open(p, "wb") as f: shutil.copyfileobj(t.extractfile(m), f, 1 << 20)
            os.utime(p, (m.mtime, m.mtime))
    print("unpacked", count)
