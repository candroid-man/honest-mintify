"""Builds small browser databases for the test drive. Usage: make-dbs.py <profile AppData folder>"""
import json, os, sqlite3, sys

app = sys.argv[1]
chrome = os.path.join(app, "Local", "Google", "Chrome", "User Data", "Default")
fox = os.path.join(app, "Roaming", "Mozilla", "Firefox", "Profiles", "abcd1234.default-release")
os.makedirs(chrome, exist_ok=True); os.makedirs(fox, exist_ok=True)

db = sqlite3.connect(os.path.join(chrome, "Login Data"))
db.execute("CREATE TABLE logins (origin_url TEXT, blacklisted_by_user INTEGER)")
db.executemany("INSERT INTO logins VALUES (?,?)", [("https://a.example", 0), ("https://b.example", 0), ("https://never.example", 1)])
db.commit(); db.close()
link = {"type": "url", "name": "Caf\u00e9 & <Shop>", "url": "https://shop.example/?a=1&b=2"}
roots = {"bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [link, {"type": "folder", "name": "Sub", "children": [link]}]},
         "other": {"type": "folder", "name": "Other bookmarks", "children": []}, "sync_transaction_version": "1"}
json.dump({"roots": roots}, open(os.path.join(chrome, "Bookmarks"), "w", encoding="utf-8"), ensure_ascii=False)

db = sqlite3.connect(os.path.join(fox, "places.sqlite"))
db.execute("CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT)")
db.execute("CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER, title TEXT, guid TEXT)")
db.execute("INSERT INTO moz_places VALUES (1,'https://fox.example/')")
db.executemany("INSERT INTO moz_bookmarks VALUES (?,?,?,?,?,?,?)", [
    (1, 2, None, 0, 0, "", "root________"), (2, 2, None, 1, 0, "menu", "menu________"), (3, 2, None, 1, 1, "toolbar", "toolbar_____"),
    (4, 2, None, 1, 2, "tags", "tags________"), (5, 1, 1, 3, 0, "Fox site", "aaaaaaaaaaaa"), (6, 2, None, 4, 0, "sometag", "bbbbbbbbbbbb"), (7, 1, 1, 6, 0, None, "cccccccccccc")])
db.commit(); db.close()
json.dump({"logins": [{"id": 1}]}, open(os.path.join(fox, "logins.json"), "w"))
open(os.path.join(fox, "key4.db"), "wb").write(b"test")
