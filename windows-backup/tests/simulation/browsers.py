"""Drives the real browsers. Usage:
  browsers.py seed-chromium chrome|edge <user data folder>
  browsers.py seed-firefox <profile folder>
  browsers.py check-firefox <profile folder>      (prints what Firefox itself can read)
  browsers.py check-import <profile folder> <bookmarks.html>
All names, sites and passwords are made up."""
import json, os, sys
from selenium import webdriver

LOGINS = [("https://mail.example.com", "margaret", "Tulip&77!"), ("https://bank.example.com", "m.smith@example.com", 'p"w,1 \u00fc'),
          ("https://shop.example.com", "maggie", "hunter2")]
MARKS = [("Family recipes", "https://recipes.example.com/?q=pie&x=1"), ("Caf\u00e9 <menu> \u2615", "https://cafe.example.com/"), ("Church newsletter", "https://church.example.com/")]


def chromium(kind, folder):
    o = webdriver.ChromeOptions() if kind == "chrome" else webdriver.EdgeOptions()
    for a in ("--headless=new", "--no-first-run", "--user-data-dir=" + folder): o.add_argument(a)
    o.add_experimental_option("excludeSwitches", ["enable-automation"])
    env = os.environ.get("CHROMEWEBDRIVER" if kind == "chrome" else "EDGEWEBDRIVER", "")
    if kind == "chrome": d = webdriver.Chrome(options=o, service=webdriver.ChromeService(os.path.join(env, "chromedriver.exe")))
    else: d = webdriver.Edge(options=o, service=webdriver.EdgeService(os.path.join(env, "msedgedriver.exe")))
    d.set_script_timeout(60)
    scheme = "chrome" if kind == "chrome" else "edge"
    try:
        print(kind, d.capabilities.get("browserVersion"))
        run = "const done=arguments[arguments.length-1]; (async()=>{%s})().then(r=>done(r),e=>done('ERR '+e));"
        for page in (["chrome://bookmarks/"] if kind == "chrome" else ["edge://favorites/", "chrome://bookmarks/"]):
            d.get(page)
            if d.execute_script("return !!(window.chrome&&chrome.bookmarks&&chrome.bookmarks.create)"): break
        print("bookmarks:", d.execute_async_script(run % "for (const [t,u] of arguments[0]) await chrome.bookmarks.create({parentId:'1',title:t,url:u}); return 'ok'", MARKS))
        for page in ([scheme + "://password-manager/passwords"] if kind == "chrome" else ["edge://wallet/passwords", "edge://settings/autofill/passwords", "edge://settings/passwords"]):
            d.get(page)
            if d.execute_script("return !!(window.chrome&&chrome.passwordsPrivate&&chrome.passwordsPrivate.addPassword)"): break
        got = d.execute_async_script(run % "await chrome.passwordsPrivate.getSavedPasswordList(); for (const [u,n,p] of arguments[0]) await chrome.passwordsPrivate.addPassword({url:u,username:n,password:p,note:'',useAccountStore:false}); return 'ok'", LOGINS)
        print("passwords:", got)
    finally:
        d.quit()
    if got != "ok":   # Edge does not offer this to scripts, so add rows to the database Edge itself just made
        import sqlite3
        db = sqlite3.connect(os.path.join(folder, "Default", "Login Data"))
        cols = [(c[1], c[2]) for c in db.execute("PRAGMA table_info(logins)") if c[1] != "id"]
        for u, n, _ in LOGINS:
            row = {"origin_url": u, "signon_realm": u + "/", "username_value": n, "password_value": b"not a real one"}
            db.execute("INSERT INTO logins (%s) VALUES (%s)" % (",".join(c for c, _ in cols), ",".join("?" * len(cols))),
                       [row.get(c, 0 if "INT" in t.upper() else b"" if "BLOB" in t.upper() else "") for c, t in cols])
        db.commit(); db.close(); print("added", len(LOGINS), "rows by hand")


def firefox(folder, script, *args):
    os.makedirs(folder, exist_ok=True)   # Firefox will not start with a profile folder that does not exist
    o = webdriver.FirefoxOptions()
    for a in ("-headless", "-profile", folder): o.add_argument(a)
    exe = os.environ.get("GECKO") or os.path.join(os.environ["GECKOWEBDRIVER"], "geckodriver.exe" if os.name == "nt" else "geckodriver")
    if os.environ.get("FIREFOX_BIN"): o.binary_location = os.environ["FIREFOX_BIN"]
    d = webdriver.Firefox(options=o, service=webdriver.FirefoxService(exe, service_args=["--allow-system-access"]))
    d.set_script_timeout(60)
    try:
        print("firefox", d.capabilities.get("browserVersion"), file=sys.stderr)
        with d.context(d.CONTEXT_CHROME):
            r = d.execute_async_script("const done=arguments[arguments.length-1]; (async()=>{%s})().then(r=>done(r),e=>done('ERR '+e));" % script, *args)
        if isinstance(r, str) and r.startswith("ERR"): sys.exit(r)
        return r
    finally:
        d.quit()


cmd, rest = sys.argv[1], sys.argv[2:]
if cmd == "seed-chromium":
    chromium(*rest)
elif cmd == "seed-firefox":
    print(firefox(rest[0], """
      const {PlacesUtils} = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs');
      // A brand new Firefox loads its default bookmarks a moment after starting and throws away any made before that.
      let quiet = 0;
      for (let i = 0; i < 15 && quiet < 3; i++) {
        quiet++;
        for (const [t,u] of arguments[1]) if (!await PlacesUtils.bookmarks.fetch({url: u})) { quiet = 0; await PlacesUtils.bookmarks.insert({parentGuid: PlacesUtils.bookmarks.toolbarGuid, title: t, url: u}); }
        await new Promise(r => ChromeUtils.importESModule('resource://gre/modules/Timer.sys.mjs').setTimeout(r, 2500));
      }
      if (quiet < 3) throw new Error('bookmarks do not stay');
      for (const [u,n,p] of arguments[0]) { const l = Cc['@mozilla.org/login-manager/loginInfo;1'].createInstance(Ci.nsILoginInfo);
        l.init(u, u, null, n, p, '', ''); await Services.logins.addLoginAsync(l); }
      return 'ok'""", LOGINS, MARKS))
elif cmd == "check-firefox":
    got = firefox(rest[0], """
      const {PlacesUtils} = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs');
      const l = (await Services.logins.getAllLogins()).map(x => [x.origin, x.username, x.password]), m = [];
      for (const u of arguments[0]) await PlacesUtils.bookmarks.fetch({url: u}, b => m.push([b.title, u]));
      return [l, m]""", [u for _, u in MARKS])
    ok = sorted(map(tuple, got[0])) == sorted(LOGINS) and sorted(map(tuple, got[1])) == sorted(MARKS)
    print("Firefox reads back %d logins and %d bookmarks" % (len(got[0]), len(got[1])))
    sys.exit(0 if ok else "Firefox contents differ")
elif cmd == "check-import":
    got = firefox(rest[0], """
      const {PlacesUtils} = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs');
      const {BookmarkHTMLUtils} = ChromeUtils.importESModule('resource://gre/modules/BookmarkHTMLUtils.sys.mjs');
      await BookmarkHTMLUtils.importFromFile(arguments[0]); const m = [];
      for (const u of arguments[1]) await PlacesUtils.bookmarks.fetch({url: u}, b => m.push([b.title, u]));
      return m""", os.path.abspath(rest[1]), [u for _, u in MARKS])
    print("imported", len(got))
    sys.exit(0 if sorted(map(tuple, got)) == sorted(MARKS) else "import differs: %r" % got)
