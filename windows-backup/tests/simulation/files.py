"""Makes a customer's files and checks them later, independently of the backup script.
  files.py make <profile folder> <seed> <truth.json> [big]
  files.py check <folder> <truth.json>"""
import hashlib, json, os, random, sys


def long(p):
    return "\\\\?\\" + os.path.abspath(p) if os.name == "nt" and not p.startswith("\\\\?\\") else p


def join(root, rel):
    return (root + "\\" + rel.replace("/", "\\")) if os.name == "nt" else os.path.join(root, rel)


def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()


def make(root, seed, truth, big):
    r = random.Random(seed); root = long(root); want = {}
    def put(rel, data):
        p = join(root, rel); os.makedirs(p.rpartition("\\")[0], exist_ok=True)
        with open(p, "wb") as f: f.write(data)
        want[rel] = hashlib.sha256(data).hexdigest()
    words = "invoice tax photo trip garden letter receipt budget school recipe wedding cabin insurance notes".split()
    exts = ".docx .xlsx .pdf .txt .jpg .heic .png .mp3".split()
    for top in "Desktop Documents Downloads Pictures Music Videos".split():
        for i in range(400):
            sub = "/".join(r.sample(words, r.randint(0, 3)))
            put("/".join(x for x in (top, sub, "%s %d%s" % (r.choice(words), i, r.choice(exts))) if x), r.randbytes(int(r.paretovariate(0.7) * 900) % 3_000_000))
    for n in ["100% done [final] (2).docx", "#1 & only; $5 = 'deal'.xlsx", "caf\u00e9 \u00fcber \u00f1.txt", "\u65e5\u672c\u8a9e \u0440\u0443\u0441\u0441\u043a\u0438\u0439.txt", "\U0001F600 party \U0001F382.jpg",
              " leading space.txt", "trailing space ", "trailing dot.", "e\u0301 combining.txt", "a" * 200 + ".txt", "-rf.txt", "--delete", "no extension", ".hidden", "CON.backup.txt", "tab,comma,semi;.csv", "50%25 %PATH% ^caret!.txt", "`tick` $(id).txt"]:
        put("Documents/Odd names/" + n, n.encode() * 3)
    put("/".join(["Documents"] + ["a rather long folder name number %02d" % i for i in range(12)] + ["deep.txt"]), b"deep")
    put("Documents/empty.txt", b""); put("loose file.txt", b"loose"); put(".ssh/config", b"Host x"); put("My Business/customers.mdb", r.randbytes(500_000))
    os.makedirs(join(root, "Documents/Empty folder"), exist_ok=True)
    if big:   # over FAT32's 4 GB limit; repetitive so it can be shipped between machines
        p = join(root, "Videos/wedding.mp4"); h = hashlib.sha256()
        with open(p, "wb") as f:
            for i in range(4300):
                b = (i.to_bytes(8, "big") * 131072); f.write(b); h.update(b)
        want["Videos/wedding.mp4"] = h.hexdigest()
    json.dump(want, open(truth, "w", encoding="utf-8"))
    print(len(want), "files made")


def check(root, truth):
    want = json.load(open(truth, encoding="utf-8")); root = long(root); bad = []
    for rel, h in want.items():
        try: got = sha(join(root, rel))
        except OSError as e: bad.append("%r: %s" % (rel, e)); continue
        if got != h: bad.append("%r: contents differ" % rel)
    print("%d of %d files identical in %s" % (len(want) - len(bad), len(want), root))
    for b in bad[:30]: print("  ", ascii(b))
    sys.exit(1 if bad else 0)


if sys.argv[1] == "make": make(sys.argv[2], int(sys.argv[3]), sys.argv[4], len(sys.argv) > 5)
else: check(sys.argv[2], sys.argv[3])
