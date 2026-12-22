import io, os, sys, sqlite3, secrets, threading, time, webbrowser
from datetime import datetime, date
from flask import Flask, g, request, session, redirect, abort, flash, render_template_string, send_file
from werkzeug.security import generate_password_hash, check_password_hash

BASE = os.path.dirname(sys.executable if getattr(sys, "frozen", False) else os.path.abspath(__file__))
DB = os.environ.get("DB_PATH", os.path.join(BASE, "data.db"))
CONF = ["عادی", "محرمانه", "خیلی محرمانه"]
STATUS = {"open": "در جریان", "done": "تأیید نهایی", "no": "رد شد"}

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 10 * 1024 * 1024
KINDS = ["داخلی", "وارده", "صادره"]
URGENCY = ["عادی", "فوری", "آنی"]
FAILS = {}

def jalali(d):
    gy, gm, gd = d.year, d.month, d.day
    g_days = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    gy2 = gy + 1 if gm > 2 else gy
    days = 355666 + 365 * gy + (gy2 + 3) // 4 - (gy2 + 99) // 100 + (gy2 + 399) // 400 + gd + g_days[gm - 1]
    jy = -1595 + 33 * (days // 12053)
    days %= 12053
    jy += 4 * (days // 1461)
    days %= 1461
    if days > 365:
        jy += (days - 1) // 365
        days = (days - 1) % 365
    jm, jd = (1 + days // 31, 1 + days % 31) if days < 186 else (7 + (days - 186) // 30, 1 + (days - 186) % 30)
    return f"{jy}/{jm:02}/{jd:02}"

def db():
    if "db" not in g:
        g.db = sqlite3.connect(DB, timeout=10)
        g.db.row_factory = sqlite3.Row
    return g.db

@app.teardown_appcontext
def close(_):
    if "db" in g:
        g.db.close()

def q(sql, *a):
    return db().execute(sql, a).fetchall()

def one(sql, *a):
    return db().execute(sql, a).fetchone()

def run(sql, *a):
    cur = db().execute(sql, a)
    db().commit()
    return cur

def init():
    con = sqlite3.connect(DB)
    con.executescript("""
    CREATE TABLE IF NOT EXISTS levels(id INTEGER PRIMARY KEY, name TEXT, refer INT, approve INT, reject INT, clear INT);
    CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY, username TEXT UNIQUE, name TEXT, pw TEXT, level INT, admin INT, active INT DEFAULT 1);
    CREATE TABLE IF NOT EXISTS letters(id INTEGER PRIMARY KEY, title TEXT, body TEXT, conf INT, need INT, holder INT, status TEXT DEFAULT 'open');
    CREATE TABLE IF NOT EXISTS log(id INTEGER PRIMARY KEY, letter INT, user INT, action TEXT, note TEXT, at TEXT);
    CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
    CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, letter INT, name TEXT, data BLOB);
    """)
    cols = [r[1] for r in con.execute("PRAGMA table_info(letters)")]
    for c, t in [("number", "TEXT"), ("kind", "INT DEFAULT 0"), ("urgency", "INT DEFAULT 0")]:
        if c not in cols:
            con.execute(f"ALTER TABLE letters ADD COLUMN {c} {t}")
    if not con.execute("SELECT 1 FROM levels").fetchone():
        con.executemany("INSERT INTO levels VALUES(?,?,?,?,?,?)", [
            (1, "کارمند", 1, 0, 0, 0), (2, "کارشناس", 1, 0, 0, 0), (3, "رئیس اداره", 1, 1, 1, 1),
            (4, "مدیر", 1, 1, 1, 1), (5, "مدیرعامل", 1, 1, 1, 2)])
    con.execute("INSERT OR IGNORE INTO meta VALUES('secret',?)", (secrets.token_hex(32),))
    con.commit()
    app.secret_key = con.execute("SELECT v FROM meta WHERE k='secret'").fetchone()[0]
    con.close()

app.config.update(SESSION_COOKIE_SAMESITE="Lax")

def me():
    return one("SELECT u.*, l.name lname, l.refer, l.approve, l.reject, l.clear FROM users u "
               "JOIN levels l ON l.id=u.level WHERE u.id=? AND u.active=1", session.get("uid"))

@app.before_request
def guard():
    session.setdefault("csrf", secrets.token_hex(16))
    if request.method == "POST" and request.form.get("csrf") != session["csrf"]:
        abort(400)
    if not one("SELECT 1 FROM users"):
        if request.path != "/setup":
            return redirect("/setup")
    elif request.path != "/login" and not me():
        return redirect("/login")

PAGE = """<!doctype html><html lang="fa" dir="rtl"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>گردش مکاتبات</title>
<style>body{font:15px/1.9 Tahoma,sans-serif;background:#eef1f4;color:#17263a;max-width:860px;margin:auto;padding:14px}
.c{background:#fff;border:1px solid #cfd7e0;border-radius:8px;padding:12px;margin:12px 0;overflow-x:auto}
input,select,textarea,button{font:inherit;padding:5px 8px;margin:3px;max-width:100%}textarea{width:95%}
button{background:#1f4e8c;color:#fff;border:0;border-radius:5px;cursor:pointer}td,th{padding:4px 8px}a{color:#1f4e8c}@media print{nav,form,button{display:none}body{background:#fff}}</style>
{% if u %}<nav><b>{{u.name}}</b> ({{u.lname}}) | <a href="/">کارتابل</a> | <a href="/password">تغییر رمز</a>
{% if u.admin %}| <a href="/admin">مدیریت</a>{% endif %}
<form method="post" action="/logout" style="display:inline"><input type="hidden" name="csrf" value="{{session.csrf}}"><button>خروج</button></form></nav>{% endif %}
{% for m in get_flashed_messages() %}<div class="c">{{m}}</div>{% endfor %}BODY"""

@app.template_filter("shamsi")
def shamsi(s):
    return jalali(datetime.strptime(s, "%Y-%m-%d %H:%M")) + s[10:]

def page(body, **kw):
    u = me()
    return render_template_string(PAGE.replace("BODY", body), u=u, KINDS=KINDS, URGENCY=URGENCY, CONF=CONF, STATUS=STATUS, **kw)

T = '<input type="hidden" name="csrf" value="{{session.csrf}}">'
USERFIELDS = """<input name="name" placeholder="نام و نام خانوادگی" required>
<input name="username" placeholder="نام کاربری" required>
<input name="password" type="password" placeholder="رمز (حداقل ۸ نویسه)" minlength="8" required>"""

def add_user(level, admin):
    f = request.form
    if len(f["password"]) < 8:
        flash("رمز باید حداقل ۸ نویسه باشد.")
        return
    try:
        run("INSERT INTO users(username,name,pw,level,admin) VALUES(?,?,?,?,?)",
            f["username"].strip().lower(), f["name"].strip(), generate_password_hash(f["password"]), level, admin)
    except sqlite3.IntegrityError:
        flash("این نام کاربری قبلاً ثبت شده است.")

@app.route("/setup", methods=["GET", "POST"])
def setup():
    if one("SELECT 1 FROM users"):
        return redirect("/")
    if request.remote_addr != "127.0.0.1":
        abort(403)
    if request.method == "POST":
        add_user(5, 1)
        return redirect("/login")
    return page('<div class="c"><h3>ساخت حساب مدیر سامانه</h3><form method="post">' + T + USERFIELDS + '<button>ساخت</button></form></div>')

@app.route("/login", methods=["GET", "POST"])
def login():
    ip = request.remote_addr
    count, since = FAILS.get(ip, (0, 0))
    if time.time() - since > 300:
        count = 0
    if request.method == "POST" and count >= 5:
        flash("تلاش‌های ناموفق زیاد است. پنج دقیقه بعد دوباره امتحان کنید.")
    elif request.method == "POST":
        u = one("SELECT * FROM users WHERE username=? AND active=1", request.form["username"].strip().lower())
        if u and check_password_hash(u["pw"], request.form["password"]):
            FAILS.pop(ip, None)
            session.clear()
            session["uid"] = u["id"]
            return redirect("/")
        FAILS[ip] = (count + 1, time.time())
        flash("نام کاربری یا رمز نادرست است.")
    return page('<div class="c"><h3>ورود</h3><form method="post">' + T +
                '<input name="username" placeholder="نام کاربری" required><input name="password" type="password" placeholder="رمز" required><button>ورود</button></form></div>')

@app.post("/logout")
def logout():
    session.clear()
    return redirect("/login")

@app.route("/password", methods=["GET", "POST"])
def password():
    if request.method == "POST":
        u, f = me(), request.form
        if check_password_hash(u["pw"], f["old"]) and len(f["new"]) >= 8:
            run("UPDATE users SET pw=? WHERE id=?", generate_password_hash(f["new"]), u["id"])
            flash("رمز تغییر کرد.")
        else:
            flash("رمز فعلی نادرست است یا رمز جدید کوتاه است.")
    return page('<div class="c"><form method="post">' + T + '<input type="password" name="old" placeholder="رمز فعلی"><input type="password" name="new" placeholder="رمز جدید"><button>تغییر رمز</button></form></div>')

def visible(u):
    return q("SELECT * FROM letters WHERE conf<=? AND (holder=? OR id IN (SELECT letter FROM log WHERE user=?)) ORDER BY id DESC",
             u["clear"], u["id"], u["id"])

def addlog(letter, action, note=""):
    run("INSERT INTO log(letter,user,action,note,at) VALUES(?,?,?,?,?)",
        letter, session["uid"], action, note, datetime.now().strftime("%Y-%m-%d %H:%M"))

def save_file(lid):
    up = request.files.get("file")
    if up and up.filename:
        run("INSERT INTO files(letter,name,data) VALUES(?,?,?)", lid, os.path.basename(up.filename), up.read())
        addlog(lid, "پیوست فایل", os.path.basename(up.filename))

@app.route("/file/<int:fid>")
def download(fid):
    f = one("SELECT * FROM files WHERE id=?", fid)
    if not f or f["letter"] not in [x["id"] for x in visible(me())]:
        abort(404)
    return send_file(io.BytesIO(f["data"]), as_attachment=True, download_name=f["name"])

@app.route("/backup", methods=["POST"])
def backup():
    if not me()["admin"]:
        abort(403)
    tmp = sqlite3.connect(":memory:")
    db().backup(tmp)
    return send_file(io.BytesIO(tmp.serialize()), as_attachment=True, download_name=f"backup-{date.today()}.db")

@app.route("/", methods=["GET", "POST"])
def home():
    u = me()
    if request.method == "POST":
        f = request.form
        conf, need = int(f["conf"]), int(f["need"])
        if conf not in range(len(CONF)) or conf > u["clear"] or not one("SELECT 1 FROM levels WHERE id=?", need):
            abort(403)
        lid = run("INSERT INTO letters(title,body,conf,need,holder) VALUES(?,?,?,?,?)",
                  f["title"], f["body"], conf, need, u["id"]).lastrowid
        run("UPDATE letters SET number=?,kind=?,urgency=? WHERE id=?", f"{jalali(date.today())[:4]}/{lid}",
            int(f.get("kind", 0)) % 3, int(f.get("urgency", 0)) % 3, lid)
        save_file(lid)
        addlog(lid, "ثبت نامه")
        return redirect(f"/letter/{lid}")
    return page('<div class="c"><h3>نامه جدید</h3><form method="post" enctype="multipart/form-data">' + T + """<input name="title" placeholder="موضوع" required>
<textarea name="body" rows="3" placeholder="متن نامه"></textarea><br>
محرمانگی <select name="conf">{% for c in CONF[:u.clear+1] %}<option value="{{loop.index0}}">{{c}}</option>{% endfor %}</select>
تأیید نهایی با <select name="need">{% for l in levels %}<option value="{{l.id}}" {% if l.id==4 %}selected{% endif %}>{{l.name}}</option>{% endfor %}</select>
نوع <select name="kind">{% for k in KINDS %}<option value="{{loop.index0}}">{{k}}</option>{% endfor %}</select>
فوریت <select name="urgency">{% for k in URGENCY %}<option value="{{loop.index0}}">{{k}}</option>{% endfor %}</select>
<input type="file" name="file"><button>ثبت</button></form></div><div class="c"><h3>کارتابل و سوابق</h3><form><input name="s" value="{{request.args.get('s','')}}" placeholder="جستجو در موضوع یا شماره"><button>جستجو</button></form>
{% for x in letters %}<p><a href="/letter/{{x.id}}">{{x.number or x.id}} - {{x.title}}</a> {% if x.urgency %}<b style="color:#a8323e">{{URGENCY[x.urgency]}}</b>{% endif %} [{{STATUS[x.status]}}]{% if x.status=='open' and x.holder==u.id %} <b>در انتظار اقدام شما</b>{% endif %}</p>
{% else %}<p>نامه‌ای ندارید.</p>{% endfor %}</div>""", letters=[x for x in visible(u) if request.args.get("s", "") in f'{x["number"]} {x["title"]}'], levels=q("SELECT * FROM levels"))

@app.route("/letter/<int:lid>", methods=["GET", "POST"])
def letter(lid):
    u = me()
    x = next((r for r in visible(u) if r["id"] == lid), None)
    if not x:
        abort(404)
    people = q("SELECT u.id,u.name,u.level,l.name lname FROM users u JOIN levels l ON l.id=u.level "
               "WHERE u.active=1 AND u.id!=? AND l.clear>=?", u["id"], x["conf"])
    if request.method == "POST":
        if x["status"] != "open" or x["holder"] != u["id"]:
            abort(403)
        if request.form["act"] == "file":
            save_file(lid)
            return redirect(request.path)
        act, note = request.form["act"], request.form.get("note", "").strip()
        to = next((p for p in people if str(p["id"]) == request.form.get("to")), None)
        status, holder = "open", u["id"]
        if act == "refer" and u["refer"] and to:
            holder, label = to["id"], "ارجاع به " + to["name"]
        elif act == "ok" and u["approve"] and u["level"] >= x["need"]:
            status, label = "done", "تأیید نهایی"
        elif act == "ok" and u["approve"] and to and to["level"] > u["level"]:
            holder, label = to["id"], "تأیید و ارسال به " + to["name"]
        elif act == "no" and u["reject"] and note:
            status, label = "no", "رد نامه"
        else:
            flash("اقدام مجاز نیست. گیرنده (برای تأیید: بالادست) یا دلیل رد را بررسی کنید.")
            return redirect(request.path)
        cur = run("UPDATE letters SET status=?,holder=? WHERE id=? AND holder=? AND status='open'", status, holder, lid, u["id"])
        if cur.rowcount:
            addlog(lid, label, note)
        return redirect("/")
    logs = q("SELECT log.*, users.name FROM log JOIN users ON users.id=log.user WHERE letter=? ORDER BY log.id", lid)
    return page("""<div class="c"><h3>{{x.title}}</h3>شماره {{x.number}} | {{KINDS[x.kind]}} | {{URGENCY[x.urgency]}} | {{CONF[x.conf]}} | {{STATUS[x.status]}}
<button onclick="print()">چاپ</button>{% for f in files %}<p>پیوست: <a href="/file/{{f.id}}">{{f.name}}</a></p>{% endfor %}<p style="white-space:pre-wrap">{{x.body}}</p></div>
<div class="c">{% for h in logs %}<p>{{h.at|shamsi}} - {{h.name}}: {{h.action}} {{h.note}}</p>{% endfor %}</div>
{% if x.status=='open' and x.holder==u.id %}<div class="c"><form method="post" enctype="multipart/form-data">""" + T + """
<input type="file" name="file"><button name="act" value="file">افزودن پیوست</button><br><select name="to"><option value="">انتخاب گیرنده</option>{% for p in people %}<option value="{{p.id}}">{{p.name}} ({{p.lname}})</option>{% endfor %}</select>
<textarea name="note" placeholder="پی‌نوشت"></textarea><br>
{% if u.refer %}<button name="act" value="refer">ارجاع</button>{% endif %}
{% if u.approve %}<button name="act" value="ok">تأیید</button>{% endif %}
{% if u.reject %}<button name="act" value="no">رد</button>{% endif %}</form></div>{% endif %}""", x=x, files=q("SELECT id,name FROM files WHERE letter=?", lid), logs=logs, people=people)

@app.route("/admin", methods=["GET", "POST"])
def admin():
    u = me()
    if not u["admin"]:
        abort(403)
    if request.method == "POST":
        f = request.form
        if f["do"] == "user":
            add_user(int(f["level"]), 0)
        elif f["do"] == "level":
            run("UPDATE levels SET name=?,refer=?,approve=?,reject=?,clear=? WHERE id=?",
                f["name"], "refer" in f, "approve" in f, "reject" in f, int(f["clear"]), int(f["id"]))
        elif f["do"] == "toggle" and int(f["id"]) != u["id"]:
            run("UPDATE users SET active=1-active WHERE id=?", int(f["id"]))
        elif f["do"] == "reset" and len(f["password"]) >= 8:
            run("UPDATE users SET pw=? WHERE id=?", generate_password_hash(f["password"]), int(f["id"]))
            flash("رمز کاربر تغییر کرد.")
        return redirect("/admin")
    return page("""<div class="c"><h3>سطوح دسترسی</h3>{% for l in levels %}<form method="post">""" + T + """
<input type="hidden" name="do" value="level"><input type="hidden" name="id" value="{{l.id}}">{{l.id}} <input name="name" value="{{l.name}}">
{% for k,t in [('refer','ارجاع'),('approve','تأیید'),('reject','رد')] %}<label><input type="checkbox" name="{{k}}" {% if l[k] %}checked{% endif %}>{{t}}</label>{% endfor %}
<select name="clear">{% for c in CONF %}<option value="{{loop.index0}}" {% if loop.index0==l.clear %}selected{% endif %}>{{c}}</option>{% endfor %}</select><button>ذخیره</button></form>{% endfor %}</div>
<div class="c"><h3>کاربر جدید</h3><form method="post">""" + T + '<input type="hidden" name="do" value="user">' + USERFIELDS + """
<select name="level">{% for l in levels %}<option value="{{l.id}}">{{l.name}}</option>{% endfor %}</select><button>افزودن</button></form>
{% for p in users %}<form method="post">""" + T + """<input type="hidden" name="do" value="toggle"><input type="hidden" name="id" value="{{p.id}}">
{{p.name}} ({{p.username}}) {{'فعال' if p.active else 'غیرفعال'}} <button>تغییر وضعیت</button></form>
<form method="post">""" + T + """<input type="hidden" name="do" value="reset"><input type="hidden" name="id" value="{{p.id}}">
<input type="password" name="password" minlength="8" placeholder="رمز جدید" required><button>بازنشانی رمز</button></form>{% endfor %}</div>
<div class="c"><form method="post" action="/backup">""" + T + """<button>دانلود نسخه پشتیبان</button></form></div>""",
        levels=q("SELECT * FROM levels"), users=q("SELECT * FROM users"))

init()

if __name__ == "__main__":
    from waitress import serve
    threading.Timer(1.5, webbrowser.open, ["http://127.0.0.1:8000"]).start()
    print("http://127.0.0.1:8000  (close this window to stop)")
    serve(app, host="0.0.0.0", port=8000)
