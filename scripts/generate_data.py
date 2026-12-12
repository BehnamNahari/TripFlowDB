import argparse, math, random, string, sys, time
from collections import defaultdict
from datetime import datetime, timedelta, timezone

import psycopg
from faker import Faker

NOW = datetime.now(timezone.utc).replace(microsecond=0)
TZ_IR = timezone(timedelta(hours=3, minutes=30))
DAY = timedelta(days=1)

# code, fa, en, province, lat, lon, weight, airports, train, bus
CITIES = [
 ("THR","تهران","Tehran","تهران",35.69,51.39,10,["THR","IKA"],1,1),
 ("MHD","مشهد","Mashhad","خراسان رضوی",36.30,59.60,6,["MHD"],1,1),
 ("IFN","اصفهان","Isfahan","اصفهان",32.65,51.67,4,["IFN"],1,1),
 ("SYZ","شیراز","Shiraz","فارس",29.59,52.58,4,["SYZ"],1,1),
 ("TBZ","تبریز","Tabriz","آذربایجان شرقی",38.08,46.29,3,["TBZ"],1,1),
 ("AWZ","اهواز","Ahvaz","خوزستان",31.32,48.67,3,["AWZ"],1,1),
 ("KER","کرمان","Kerman","کرمان",30.28,57.08,2,["KER"],1,1),
 ("RAS","رشت","Rasht","گیلان",37.28,49.58,2,["RAS"],0,1),
 ("QOM","قم","Qom","قم",34.64,50.88,2,[],1,1),
 ("AZD","یزد","Yazd","یزد",31.90,54.36,2,["AZD"],1,1),
 ("BND","بندرعباس","Bandar Abbas","هرمزگان",27.18,56.27,3,["BND"],1,1),
 ("KSH","کرمانشاه","Kermanshah","کرمانشاه",34.31,47.07,2,["KSH"],1,1),
 ("OMH","ارومیه","Urmia","آذربایجان غربی",37.55,45.08,2,["OMH"],1,1),
 ("ZAH","زاهدان","Zahedan","سیستان و بلوچستان",29.49,60.86,1,["ZAH"],0,1),
 ("HDM","همدان","Hamadan","همدان",34.80,48.51,1,["HDM"],1,1),
 ("SRY","ساری","Sari","مازندران",36.56,53.06,1,["SRY"],1,1),
 ("AJK","اراک","Arak","مرکزی",34.09,49.69,1,["AJK"],1,1),
 ("ADU","اردبیل","Ardabil","اردبیل",38.25,48.30,1,["ADU"],0,1),
 ("XBJ","بیرجند","Birjand","خراسان جنوبی",32.87,59.22,1,["XBJ"],0,1),
 ("BUZ","بوشهر","Bushehr","بوشهر",28.92,50.84,1,["BUZ"],0,1),
 ("JWN","زنجان","Zanjan","زنجان",36.68,48.48,1,["JWN"],1,1),
 ("SDG","سنندج","Sanandaj","کردستان",35.31,47.00,1,["SDG"],0,1),
 ("KHD","خرم‌آباد","Khorramabad","لرستان",33.49,48.35,1,["KHD"],1,1),
 ("GBT","گرگان","Gorgan","گلستان",36.84,54.43,1,["GBT"],1,1),
 ("SMN","سمنان","Semnan","سمنان",35.58,53.39,1,[],1,1),
 ("IIL","ایلام","Ilam","ایلام",33.64,46.42,1,["IIL"],0,1),
 ("YES","یاسوج","Yasuj","کهگیلویه و بویراحمد",30.67,51.59,1,["YES"],0,1),
 ("CQD","شهرکرد","Shahrekord","چهارمحال و بختیاری",32.33,50.86,1,["CQD"],0,1),
 ("QZV","قزوین","Qazvin","قزوین",36.27,50.00,1,[],0,1),
 ("KIH","کیش","Kish","هرمزگان",26.54,53.98,2,["KIH"],0,0),
 ("ZBR","چابهار","Chabahar","سیستان و بلوچستان",25.29,60.64,1,["ZBR"],0,1),
]
AIRLINES = [("ایران‌ایر","IR"),("ماهان","W5"),("آسمان","EP"),("قشم‌ایر","QB"),("کاسپین","IV"),("تابان","HH"),("وارش","VR"),("آتا","I3")]
RAIL = ["رجا","فدک","سیر و سفر ریلی","ریل‌پرداز","پیام‌ریل"]
BUS_CO = ["همسفر","ایران‌پیما","سیروسفر","تعاونی ۱۱","عصر ایران","رویال سفر","ماهان‌بوس","آسیا‌پیما","اطلس‌سفر","ستاره‌سفر","پارس‌سفر","نیل‌سفر"]
PLANES = [("Fokker 100",108),("MD-82",150),("Airbus A320",168),("Boeing 737-800",180)]
TRAINS = [("قطار ۶ واگنه",120),("قطار ۹ واگنه",180),("قطار ۱۲ واگنه",240)]
BUSES = [("اسکانیا (معمولی)",40,"standard"),("اسکانیا (VIP)",32,"vip"),("ولوو (تخت‌شو)",26,"sleeper")]
SUBJECTS = ["تاخیر در صدور بلیط","درخواست استرداد وجه","تغییر مشخصات مسافر","مشکل در پرداخت","کد تخفیف اعمال نشد","سوال درباره‌ی بار مجاز","لغو سفر توسط شرکت","اصلاح نام مسافر"]
USER_MSG = ["سلام، وقت بخیر. لطفاً وضعیت درخواست من را بررسی کنید.","مبلغ از حساب من کسر شده ولی بلیط صادر نشده.","ممنون می‌شوم هرچه زودتر پیگیری کنید.","هنوز پاسخی دریافت نکرده‌ام.","متشکرم، مشکل حل شد."]
STAFF_MSG = ["سلام، درخواست شما در حال بررسی است.","اطلاعات سفارش شما را دریافت کردیم و پیگیری می‌کنیم.","مشکل برطرف شد، لطفاً دوباره بررسی کنید.","مبلغ طی ۴۸ ساعت کاری به کیف پول شما برمی‌گردد."]
REVIEWS = {1:["سفر بسیار ناراحت‌کننده‌ای بود.","تاخیر زیاد و برخورد نامناسب."],
           2:["انتظار بهتری داشتم.","کیفیت خدمات پایین بود."],
           3:["معمولی بود، نه خوب نه بد.","قابل قبول ولی جای بهتر شدن دارد."],
           4:["سفر خوبی بود، پیشنهاد می‌کنم.","دقیق و راحت، فقط کمی تاخیر داشت."],
           5:["عالی بود، حتماً دوباره استفاده می‌کنم.","همه‌چیز سر وقت و تمیز بود."]}

def hav(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (a[4], a[5], b[4], b[5]))
    h = math.sin((la2-la1)/2)**2 + math.cos(la1)*math.cos(la2)*math.sin((lo2-lo1)/2)**2
    return 2*6371*math.asin(math.sqrt(h))

def national_id(rng):
    while True:
        d = [rng.randint(0, 9) for _ in range(9)]
        if len(set(d)) > 1:
            r = sum(x*(10-i) for i, x in enumerate(d)) % 11
            return "".join(map(str, d)) + str(r if r < 2 else 11-r)

def category(birth, on):
    y = on.year - birth.year - ((on.month, on.day) < (birth.month, birth.day))
    return "infant" if y < 2 else "child" if y < 12 else "adult"

def between(rng, a, b):
    return a + (b-a)*rng.random()

def pick(rng, items, weights):
    return rng.choices(items, weights=weights, k=1)[0]

def copy(cur, table, cols, rows):
    n = 0
    with cur.copy(f"COPY {table} ({','.join(cols)}) FROM STDIN") as cp:
        for r in rows:
            cp.write_row(r); n += 1
    print(f"  {table:<20}{n:>10,}")
    return n

TRIGGER_TABLES = ["app_user","booking","ticket","payment","wallet","refund","coupon","trip","trip_seat",
                  "passenger","review","support_case","flight_trip","train_trip","bus_trip"]
DATA_TABLES = ["audit_log","support_message","support_case","review","wallet_transaction","coupon_usage","refund",
               "payment","ticket","booking","coupon","passenger","wallet","user_role","app_user","trip_fare",
               "trip_seat","bus_trip","train_trip","flight_trip","trip","route","vehicle","provider","station","city"]
IDENTITY = [("city","city_id"),("station","station_id"),("provider","provider_id"),("vehicle","vehicle_id"),
            ("route","route_id"),("trip","trip_id"),("trip_seat","trip_seat_id"),("app_user","user_id"),
            ("passenger","passenger_id"),("wallet","wallet_id"),("coupon","coupon_id"),("booking","booking_id"),
            ("ticket","ticket_id"),("payment","payment_id"),("refund","refund_id"),("coupon_usage","usage_id"),
            ("wallet_transaction","tx_id"),("review","review_id"),("support_case","case_id"),
            ("support_message","message_id")]

# ======================================================================
def bulk_load(conn, args, rng, fk):
    cur = conn.cursor()
    sc = args.scale
    cur.execute("SELECT trip_type, name, seat_class_id FROM seat_class")
    cls = {(t, n): i for t, n, i in cur.fetchall()}
    cur.execute("SELECT name, role_id FROM role")
    roles = dict(cur.fetchall())

    # ---------------- geography
    cities, stations = [], []
    st_by = defaultdict(list)                       # (city_code, type) -> [station_id]
    sid = 0
    for cid, c in enumerate(CITIES, 1):
        cities.append((cid, c[1], c[2], c[3]))
    for cid, c in enumerate(CITIES, 1):
        for a in c[7]:
            sid += 1; stations.append((sid, cid, "airport", f"فرودگاه {c[1]}" + (f" ({a})" if len(c[7]) > 1 else ""), a)); st_by[(c[0], "flight")].append(sid)
        if c[8]:
            sid += 1; stations.append((sid, cid, "train_station", f"ایستگاه راه‌آهن {c[1]}", f"RT-{c[0]}")); st_by[(c[0], "train")].append(sid)
        if c[9]:
            sid += 1; stations.append((sid, cid, "bus_terminal", f"ترمینال {c[1]}", f"BT-{c[0]}")); st_by[(c[0], "bus")].append(sid)

    # ---------------- providers & vehicles
    providers, vehicles = [], []
    veh = defaultdict(list)                         # type -> [dict]
    pid = vid = 0
    def add_provider(name, ptype, n_veh, maker):
        nonlocal pid, vid
        pid += 1; providers.append((pid, name, ptype, f"021{rng.randint(10000000,99999999)}", f"info{pid}@example.ir", True))
        for _ in range(n_veh):
            vid += 1; model, cap, extra, vtype, tkey = maker()
            vehicles.append((vid, pid, vtype, model, f"{tkey}-{vid:05d}", cap))
            veh[tkey].append({"id": vid, "prov": pid, "cap": cap, "extra": extra, "free": NOW - 400*DAY, "code": None})
        return pid
    for name, code in AIRLINES:
        p = add_provider(name, "airline", rng.randint(5, 8),
                         lambda: (lambda m: (m[0], m[1], None, "airplane", "flight"))(rng.choice(PLANES)))
        for v in veh["flight"]:
            if v["prov"] == p: v["code"] = code
    for name in RAIL:
        add_provider(name, "rail", rng.randint(5, 7), lambda: (lambda m: (m[0], m[1], None, "train", "train"))(rng.choice(TRAINS)))
    for name in BUS_CO:
        add_provider(name, "bus_company", rng.randint(12, 18),
                     lambda: (lambda m: (m[0], m[1], m[2], "bus", "bus"))(pick(rng, BUSES, [55, 30, 15])))

    # ---------------- routes
    def make_routes(kind, n_pairs, factor):
        ok = [c for c in CITIES if st_by.get((c[0], kind))]
        pairs = [(a, b) for i, a in enumerate(ok) for b in ok[i+1:]]
        key = lambda ab: rng.random() ** (1.0/(ab[0][6]*ab[1][6]))
        out = []
        for a, b in sorted(pairs, key=key, reverse=True)[:n_pairs]:
            sa, sb = rng.choice(st_by[(a[0], kind)]), rng.choice(st_by[(b[0], kind)])
            d = max(30, int(hav(a, b)*factor))
            out.append((sa, sb, d, a[6]*b[6])); out.append((sb, sa, d, a[6]*b[6]))
        return out
    routes, route_info = [], {}
    rid = 0
    for kind, n_pairs, factor in (("flight", int(70*max(sc,0.3)), 1.0), ("train", int(24*max(sc,0.3)), 1.25), ("bus", int(90*max(sc,0.3)), 1.25)):
        for sa, sb, d, w in make_routes(kind, n_pairs, factor):
            rid += 1; routes.append((rid, sa, sb, d)); route_info[rid] = {"kind": kind, "dist": d, "pop": w}

    # ---------------- trips, subtypes, seats, fares
    n_trips = {"flight": int(1200*sc), "train": int(500*sc), "bus": int(1500*sc)}
    by_kind = {k: [r for r, i in route_info.items() if i["kind"] == k] for k in n_trips}
    HOURS = {"flight": ([6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23], [3,5,6,5,4,3,3,4,5,5,4,4,4,3,2,1,1,1]),
             "train": ([7,9,12,15,18,20,21,22], [3,3,3,3,3,4,5,4]),
             "bus": ([6,8,10,14,17,19,21,22,23], [2,3,3,3,4,5,5,4,2])}
    raw = []
    for kind, n in n_trips.items():
        rs = by_kind[kind]; rw = [route_info[r]["pop"] for r in rs]
        for _ in range(n):
            r = pick(rng, rs, rw)
            day = (NOW.astimezone(TZ_IR).date() + timedelta(days=rng.randint(-120, 75)))
            h = pick(rng, *HOURS[kind]); m = rng.choice([0,15,30,45] if kind == "flight" else [0,30])
            dep = datetime(day.year, day.month, day.day, h, m, tzinfo=TZ_IR).astimezone(timezone.utc)
            dist = route_info[r]["dist"]
            mins = {"flight": 45 + dist/12, "train": dist/70*60, "bus": dist/62*60}[kind]
            raw.append((dep, dep + timedelta(minutes=int(mins/5)*5 + 5), kind, r))
    raw.sort()
    trips, flights, trains, busses, seats, fares = [], [], [], [], [], []
    T = {}                                          # trip_id -> info
    tid = sid_seat = 0
    for dep, arr, kind, r in raw:
        free = [v for v in veh[kind] if v["free"] <= dep]
        if not free: continue
        v = rng.choice(free); v["free"] = arr + timedelta(hours=2)
        tid += 1
        status = "completed" if arr <= NOW else "departed" if dep <= NOW else ("cancelled" if rng.random() < 0.015 else "scheduled")
        created = min(dep - timedelta(days=rng.randint(60, 120)), NOW - DAY)
        trips.append((tid, kind, v["id"], r, dep, arr, status, created, created))
        dist = route_info[r]["dist"]; luck = between(rng, 0.85, 1.35)
        if kind == "flight":
            flights.append((tid, "flight", f"{v['code']}{rng.randint(100, 9999)}", rng.choice(["T1","T2","T4","T6"]), rng.choice([20,20,25,30])))
            base, f_child, f_inf = (6_000_000 + dist*45_000)*luck, .75, .10
            nb = v["cap"]//12
            classes = [(cls[("flight","economy")], v["cap"]-nb, 1.0), (cls[("flight","business")], nb, 2.4)]
        elif kind == "train":
            trains.append((tid, "train", f"R{rng.randint(100, 999)}", rng.random() < .5, rng.choice(["۴ نفره","۶ نفره","صندلی"])))
            base, f_child, f_inf = (2_000_000 + dist*9_000)*luck, .5, 0.0
            nf = v["cap"]//6
            classes = [(cls[("train","standard")], v["cap"]-nf, 1.0), (cls[("train","first_class")], nf, 1.7)]
        else:
            busses.append((tid, "bus", v["extra"], v["extra"] != "standard", rng.random() < .5))
            base, f_child, f_inf = (1_000_000 + dist*5_000)*luck, .5, 0.0
            classes = [(cls[("bus","standard" if v["extra"] == "standard" else "vip")], v["cap"], 1.0 if v["extra"] == "standard" else 1.5)]
        pools = {}; seat_no = 0
        for cid_, count, mult in classes:
            p = int(round(base*mult, -4))
            for cat, f in (("adult", 1.0), ("child", f_child), ("infant", f_inf)):
                fares.append((tid, cid_, cat, int(round(p*f, -4))))
            ids = []
            for _ in range(count):
                seat_no += 1; sid_seat += 1
                if kind == "flight": num = f"{(seat_no-1)//6+1}{'ABCDEF'[(seat_no-1)%6]}"
                elif kind == "train": num = f"{(seat_no-1)//60+1}-{(seat_no-1)%60+1}"
                else: num = str(seat_no)
                seats.append((sid_seat, tid, cid_, num)); ids.append(sid_seat)
            rng.shuffle(ids); pools[cid_] = ids
        T[tid] = {"kind": kind, "dep": dep, "arr": arr, "status": status, "pools": pools, "route": r,
                  "fare": {c[0]: {} for c in classes}, "classes": [c[0] for c in classes]}
    for (t, c, cat, p) in fares: T[t]["fare"][c][cat] = p

    # ---------------- users, passengers, wallets
    fake_hash_chars = string.ascii_letters + string.digits + "./"
    n_cust = int(20000*sc); n_sup, n_adm = 12, 3
    users, user_roles, passengers, wallets = [], [], [], []
    U = []                                           # customer dicts
    used_nid = set(); pass_id = 0
    def new_passenger(uid, birth, gender, self_flag, reg):
        nonlocal pass_id
        pass_id += 1
        first = fk.first_name_male() if gender == "male" else fk.first_name_female()
        if rng.random() < .04:
            nid, pp, nat = None, "P" + "".join(rng.choices(string.digits, k=8)), rng.choice(["IQ","AF","TR","PK"])
        else:
            while True:
                nid = national_id(rng)
                if nid not in used_nid: used_nid.add(nid); break
            pp, nat = None, "IR"
        passengers.append((pass_id, uid, first, fk.last_name(), nid, pp, birth, gender, nat, reg, reg))
        return {"id": pass_id, "birth": birth}
    total_users = n_cust + n_sup + n_adm
    for uid in range(1, total_users + 1):
        staff = uid > n_cust
        reg = NOW - timedelta(seconds=int(rng.random()*(330 if not staff else 400)*86400)) - DAY
        st = "active" if staff or rng.random() < .97 else pick(rng, ["suspended","deleted"], [5, 1])
        users.append((uid, f"user{uid}@example.com", f"09{10 + uid % 40:02d}{uid:07d}",
                      "$2b$12$" + "".join(rng.choices(fake_hash_chars, k=53)), fk.first_name(), fk.last_name(), st, reg, reg,
                      min(NOW, reg + DAY*30) if st == "deleted" else None))
        rname = "customer" if not staff else ("support" if uid <= n_cust + n_sup else "admin")
        user_roles.append((uid, roles[rname]))
        wallets.append((uid, uid, 0, reg))
        if staff: continue
        saved = []
        g = rng.choice(["male","female"])
        saved.append(new_passenger(uid, NOW.date() - timedelta(days=int(rng.uniform(18, 75)*365.25)), g, True, reg))
        for _ in range(pick(rng, [0,1,2,3,4], [30, 30, 20, 12, 8])):
            ageclass = pick(rng, ["infant","child","adult"], [6, 20, 74])
            yrs = {"infant": rng.uniform(0.1, 1.9), "child": rng.uniform(2.1, 11.9), "adult": rng.uniform(18, 70)}[ageclass]
            saved.append(new_passenger(uid, NOW.date() - timedelta(days=int(yrs*365.25)), rng.choice(["male","female"]), False, reg))
        if st == "active": U.append({"id": uid, "reg": reg, "saved": saved})

    # ---------------- coupons
    coupons = []; C = []
    for i in range(1, int(40*max(sc, .3)) + 1):
        pct = rng.random() < .65
        start = NOW - timedelta(days=rng.randint(20, 150)) if i % 8 else NOW + timedelta(days=rng.randint(10, 40))
        end = start + timedelta(days=rng.randint(20, 120))
        val = rng.choice([5,10,15,20,25]) if pct else rng.choice([1,2,3,5])*1_000_000
        mx = rng.choice([2_000_000, 5_000_000, 10_000_000]) if pct else None
        mn = rng.choice([0, 10_000_000, 20_000_000, 30_000_000])
        tot = rng.choice([200, 800, 2000, 5000, None]); pul = pick(rng, [1,2,3], [85, 10, 5])
        act = rng.random() < .92
        coupons.append((i, f"{rng.choice(['WELCOME','SUMMER','NOWRUZ','TRAVEL','VIP','FRIDAY'])}{val if pct else val//1_000_000}-{i}",
                        "percent" if pct else "fixed", val, mx, mn, start, end, tot, pul, act))
        C.append({"id": i, "pct": pct, "val": val, "max": mx, "min": mn, "from": start, "to": end, "tot": tot, "pul": pul, "act": act,
                  "used": 0, "by_user": defaultdict(int)})

    # ---------------- booking plans (processed in time order)
    live = [t for t, i in T.items() if i["status"] != "cancelled"]
    tw = [route_info[T[t]["route"]]["pop"] * (1.0 if T[t]["dep"] <= NOW else .45) for t in live]
    cum = []; s = 0
    for w in tw: s += w; cum.append(s)
    plans = []
    for _ in range(int(90000*sc)):
        t = rng.choices(live, cum_weights=cum, k=1)[0]; dep = T[t]["dep"]
        lo = max(dep - 45*DAY, NOW - 45*DAY) if dep > NOW else dep - 45*DAY
        hi = min(dep - timedelta(hours=1), NOW - timedelta(minutes=16))
        if hi <= lo: continue
        plans.append((lo + (hi-lo)*(rng.random()**0.7), t, "normal"))
    fut = [t for t in live if T[t]["status"] == "scheduled"]
    for _ in range(int(40*sc) + 5):
        plans.append((NOW - timedelta(minutes=rng.uniform(1, 13)), rng.choice(fut), "pending"))
    plans.sort(key=lambda p: p[0])

    bookings, tickets, payments, refunds, usages, reviews = [], [], [], [], [], []
    cases, messages = [], []
    wallet_ev = defaultdict(list)
    bid = tkid = payid = refid = usid = revid = caseid = msgid = 0; seq = 0
    staff_sup = list(range(n_cust + 1, n_cust + n_sup + 1))
    def ev(uid, t, kind, amt, p=None, r=None):
        nonlocal seq; seq += 1; wallet_ev[uid].append((t, seq, kind, amt, p, r))
    def gref(): return "BNK" + "".join(rng.choices(string.digits, k=12))
    def pen_for(hours): return 10 if hours >= 72 else 30 if hours >= 24 else 50

    skipped = 0
    for created, t, mode in plans:
        T_ = T[t]; dep = T_["dep"]
        usr = None
        for _ in range(15):
            u = U[int(len(U)*rng.random()**1.6)]
            if u["reg"] <= created: usr = u; break
        if not usr: skipped += 1; continue
        cand = usr["saved"]; k = min(pick(rng, [1,2,3,4,5,6], [42,28,13,10,4,3]), len(cand))
        for _ in range(10):
            group = rng.sample(cand, k)
            cats = [category(p["birth"], dep.astimezone(TZ_IR).date()) for p in group]
            if "adult" in cats: break
        else: skipped += 1; continue
        need = sum(1 for c in cats if c != "infant")
        order = T_["classes"][:] if rng.random() < .88 else T_["classes"][::-1]
        chosen = next((c for c in order if len(T_["pools"][c]) >= need), None)
        if chosen is None: skipped += 1; continue
        fare = T_["fare"][chosen]
        bid += 1
        rows = []; sub = 0
        for p, c in zip(group, cats):
            seat = None if c == "infant" else T_["pools"][chosen].pop()
            tkid += 1; sub += fare[c]
            rows.append([tkid, bid, p["id"], t, seat, chosen, c, fare[c], None, "reserved", created, created])
        # coupon (limits counted over ALL usages = stricter than the rule)
        disc = 0; coupon = None
        if mode == "normal" and rng.random() < .14:
            for c in rng.sample(C, min(6, len(C))):
                if (c["act"] and c["from"] <= created <= c["to"] and sub >= c["min"] and (c["tot"] is None or c["used"] < c["tot"])
                        and c["by_user"][usr["id"]] < c["pul"]):
                    d = (sub * c["val"]) // 100 if c["pct"] else c["val"]
                    if c["max"]: d = min(d, c["max"])
                    disc = min(d, sub - 10_000); coupon = c; break
        total = sub - disc
        if coupon:
            coupon["used"] += 1; coupon["by_user"][usr["id"]] += 1; usid += 1
            usages.append((usid, coupon["id"], usr["id"], bid, created + timedelta(seconds=5)))
        uid = usr["id"]; hold = created + timedelta(minutes=15)

        if mode == "pending":
            status, exp = "pending", hold
        else:
            r = rng.random()
            status = "confirmed" if r < .86 else "expired" if r < .95 else "cancelled"
            exp = None if status == "confirmed" else hold

        if status in ("expired", "cancelled"):
            for row in rows: row[9] = "cancelled"; row[11] = hold if status == "expired" else created + timedelta(minutes=rng.randint(1, 10))
            for row in rows:                                   # free the seats again
                if row[4]: T_["pools"][chosen].append(row[4])
            if status == "expired":
                x = rng.random()
                if x < .7:
                    payid += 1; payments.append((payid, bid, "gateway", total, "failed", None, None, created + timedelta(seconds=rng.randint(10, 60))))
                elif x < .8 and total > 20_000:
                    w = max(10_000, int(total*rng.uniform(.2, .6)//10_000*10_000))
                    payid += 1; payments.append((payid, bid, "wallet", w, "success", None, created + timedelta(seconds=40), created + timedelta(seconds=40)))
                    ev(uid, created + timedelta(seconds=40), "payment", w, payid)
                    ev(uid, hold, "refund", w, payid)
                    payid += 1; payments.append((payid, bid, "gateway", total - w, "failed", None, None, created + timedelta(seconds=50)))
        elif status == "confirmed":
            for row in rows: row[9] = "issued"; row[8] = f"TK{row[0]:010d}"
            t_pay = created + timedelta(seconds=rng.randint(30, 540))
            if rng.random() < .06:
                payid += 1; payments.append((payid, bid, "gateway", total, "failed", None, None, created + timedelta(seconds=rng.randint(10, 29))))
            m = pick(rng, ["gateway","wallet","mixed"], [68, 17, 15])
            if total < 20_000: m = "gateway"
            wpart = total if m == "wallet" else int(total*rng.uniform(.2, .7)//10_000*10_000) if m == "mixed" else 0
            if m == "mixed" and not 0 < wpart < total: m, wpart = "gateway", 0
            if wpart:
                payid += 1; payments.append((payid, bid, "wallet", wpart, "success", None, t_pay, t_pay))
                ev(uid, t_pay, "payment", wpart, payid)
            if total - wpart > 0:
                payid += 1; payments.append((payid, bid, "gateway", total - wpart, "success", gref(), t_pay, t_pay))
            # cancellation / refund
            if rng.random() < .11:
                lo_c, hi_c = created + timedelta(minutes=30), min(dep - timedelta(hours=1), NOW - timedelta(minutes=1))
                if hi_c > lo_c:
                    ct = lo_c + (hi_c - lo_c)*rng.random()
                    victims = rows if rng.random() < .25 else [rng.choice(rows)]
                    pct = pen_for((dep - ct).total_seconds()/3600)
                    for row in victims:
                        share = (row[7]*total*2 + sub) // (2*sub) if sub else 0     # round half up
                        amt = share*(100 - pct)//100
                        to_wallet = rng.random() < .7
                        refid += 1
                        refunds.append((refid, row[0], pct, amt, "wallet" if to_wallet else "bank",
                                        "completed" if (to_wallet or (NOW-ct).days > 3) else "pending", ct))
                        if to_wallet and amt > 0: ev(uid, ct, "refund", amt, None, refid)
                        row[9] = "refunded" if amt > 0 else "cancelled"; row[11] = ct
                    if all(r[9] in ("refunded", "cancelled") for r in rows): status = "cancelled"
            # review
            if status == "confirmed" and T_["arr"] <= NOW and rng.random() < .28:
                rt = T_["arr"] + timedelta(hours=rng.uniform(1, 150))
                if rt <= NOW:
                    revid += 1; rate = pick(rng, [1,2,3,4,5], [4, 6, 15, 35, 40])
                    reviews.append((revid, bid, uid, rate, rng.choice(REVIEWS[rate]), rt))
        for row in rows: tickets.append(tuple(row))
        bookings.append((bid, uid, status, exp, sub, disc, total, created, max(r[11] for r in rows)))
        # support
        if mode == "normal" and status != "pending" and rng.random() < .07:
            ct = created + timedelta(hours=rng.uniform(1, 240))
            if ct <= NOW:
                caseid += 1; age = (NOW - ct).days
                cst = "closed" if age > 30 else pick(rng, ["resolved","closed","in_progress","open"], [40, 30, 20, 10]) if age > 5 else pick(rng, ["open","in_progress","resolved"], [40, 40, 20])
                asg = None if cst == "open" and rng.random() < .5 else rng.choice(staff_sup)
                cases.append((caseid, uid, bid, asg, rng.choice(SUBJECTS), cst, pick(rng, ["low","normal","high","urgent"], [20, 55, 20, 5]), ct, ct))
                t_ = ct; msgid += 1; messages.append((msgid, caseid, uid, rng.choice(USER_MSG), t_))
                if asg:
                    for j in range(rng.randint(1, 4)):
                        t_ = min(NOW, t_ + timedelta(hours=rng.uniform(.2, 20))); msgid += 1
                        messages.append((msgid, caseid, asg if j % 2 == 0 else uid, rng.choice(STAFF_MSG if j % 2 == 0 else USER_MSG), t_))
    print(f"  (skipped {skipped:,} plans: sold out / no eligible user)")

    # ---------------- wallet ledger (never negative, chain-consistent)
    wtx, final_bal = [], {}; txid = 0
    for u in range(1, total_users + 1):
        if u <= n_cust and rng.random() < .35:
            for _ in range(rng.randint(1, 3)):
                ev(u, NOW - timedelta(days=rng.uniform(1, 300)), "deposit", rng.choice([5, 10, 20, 50])*1_000_000)
    for uid, evs in wallet_ev.items():
        evs.sort(key=lambda e: (e[0], e[1])); bal = 0; prev = None
        for (t, _, kind, amt, p, r) in evs:
            if kind == "payment" and bal < amt:
                dep_amt = ((amt - bal + 999_999)//1_000_000 + rng.randint(0, 3))*1_000_000
                td = t - timedelta(seconds=rng.randint(20, 120))
                if prev and td < prev: td = prev
                bal += dep_amt; txid += 1; wtx.append((txid, uid, "deposit", dep_amt, bal, None, None, td)); prev = td
            bal += -amt if kind == "payment" else amt
            if prev and t < prev: t = prev
            txid += 1; wtx.append((txid, uid, kind, amt, bal, p, r, t)); prev = t
        final_bal[uid] = (bal, prev)
    wallets = [(w[0], w[1], final_bal.get(w[1], (0, None))[0], final_bal.get(w[1], (0, w[3]))[1] or w[3]) for w in wallets]

    # ---------------- LOAD
    print("Loading...")
    t0 = time.time()
    mk = lambda lst, f: (f(x) for x in lst)
    copy(cur, "city", ["city_id","name_fa","name_en","province"], cities)
    copy(cur, "station", ["station_id","city_id","station_type","name","code"], stations)
    copy(cur, "provider", ["provider_id","name","provider_type","phone","email","is_active"], providers)
    copy(cur, "vehicle", ["vehicle_id","provider_id","vehicle_type","model","registration_code","capacity"], vehicles)
    copy(cur, "route", ["route_id","origin_station_id","destination_station_id","distance_km"], routes)
    copy(cur, "trip", ["trip_id","trip_type","vehicle_id","route_id","departure_time","arrival_time","status","created_at","updated_at"], trips)
    copy(cur, "flight_trip", ["trip_id","trip_type","flight_number","terminal","baggage_allowance_kg"], flights)
    copy(cur, "train_trip", ["trip_id","trip_type","train_number","has_meal","compartment_type"], trains)
    copy(cur, "bus_trip", ["trip_id","trip_type","bus_class","has_wc","has_wifi"], busses)
    copy(cur, "trip_seat", ["trip_seat_id","trip_id","seat_class_id","seat_number"], seats)
    copy(cur, "trip_fare", ["trip_id","seat_class_id","passenger_category","price"], fares)
    copy(cur, "app_user", ["user_id","email","phone","password_hash","first_name","last_name","status","created_at","updated_at","deleted_at"], users)
    copy(cur, "user_role", ["user_id","role_id"], user_roles)
    copy(cur, "wallet", ["wallet_id","user_id","balance","updated_at"], wallets)
    copy(cur, "passenger", ["passenger_id","owner_user_id","first_name","last_name","national_id","passport_no","birth_date","gender","nationality","created_at","updated_at"], passengers)
    copy(cur, "coupon", ["coupon_id","code","discount_type","discount_value","max_discount","min_purchase","valid_from","valid_to","max_total_uses","per_user_limit","is_active"], coupons)
    copy(cur, "booking", ["booking_id","user_id","status","expires_at","subtotal","discount_amount","total_amount","created_at","updated_at"], bookings)
    copy(cur, "ticket", ["ticket_id","booking_id","passenger_id","trip_id","trip_seat_id","seat_class_id","passenger_category","price_paid","ticket_number","status","created_at","updated_at"], tickets)
    copy(cur, "payment", ["payment_id","booking_id","method","amount","status","gateway_ref","paid_at","created_at"], payments)
    copy(cur, "refund", ["refund_id","ticket_id","penalty_percent","refund_amount","destination","status","created_at"], refunds)
    copy(cur, "coupon_usage", ["usage_id","coupon_id","user_id","booking_id","used_at"], usages)
    copy(cur, "wallet_transaction", ["tx_id","wallet_id","tx_type","amount","balance_after","related_payment_id","related_refund_id","created_at"], wtx)
    copy(cur, "review", ["review_id","booking_id","user_id","rating","comment","created_at"], reviews)
    copy(cur, "support_case", ["case_id","user_id","booking_id","assigned_to","subject","status","priority","created_at","updated_at"], cases)
    copy(cur, "support_message", ["message_id","case_id","sender_id","body","sent_at"], messages)
    print(f"  loaded in {time.time()-t0:.1f}s")

# ======================================================================
def api_phase(conn, args, rng):
    """Real business functions, triggers ON, plus requests that MUST fail."""
    n = args.api_bookings
    conn.autocommit = True
    print(f"API phase: {n} booking flows through create_booking / apply_coupon / pay_booking ...")
    cur = conn.cursor()
    cur.execute("""SELECT a.trip_id, a.seat_class_id FROM v_trip_availability a JOIN trip t USING (trip_id)
                    WHERE t.status = 'scheduled' AND t.departure_time > now() + interval '2 days' AND a.available_seats >= 4
                    ORDER BY random() LIMIT %s""", (max(n, 50),))
    targets = cur.fetchall()
    cur.execute("""SELECT u.user_id, array_agg(p.passenger_id)
                     FROM app_user u
                     JOIN user_role ur ON ur.user_id = u.user_id
                     JOIN role r ON r.role_id = ur.role_id AND r.name = 'customer'
                     JOIN passenger p ON p.owner_user_id = u.user_id
                    WHERE u.status = 'active'
                    GROUP BY u.user_id ORDER BY random() LIMIT %s""", (n,))
    people = cur.fetchall()
    cur.execute("SELECT code FROM coupon WHERE is_active AND now() BETWEEN valid_from AND valid_to")
    codes = [r[0] for r in cur.fetchall()]
    stats = defaultdict(int)

    def call(sql, params, expect=None):
        """returns (ok, value); a business-rule rejection is counted, not raised"""
        try:
            with conn.transaction():
                c = conn.cursor(); c.execute(sql, params); r = c.fetchone()
            return True, (r[0] if r else None)
        except psycopg.errors.RaiseException as e:
            code = e.diag.message_primary.split(":")[0]
            stats[f"rejected:{code}"] += 1
            if expect and code != expect:
                stats["UNEXPECTED_ERROR"] += 1; print("  unexpected:", e.diag.message_primary)
            return False, None

    import json
    for i in range(min(n, len(people), len(targets))):
        uid, plist = people[i]; trip, klass = targets[i]
        items = [{"passenger_id": p, "seat_class_id": klass} for p in rng.sample(plist, min(len(plist), rng.randint(1, 3)))]
        ok, b = call("SELECT create_booking(%s,%s,%s::jsonb)", (uid, trip, json.dumps(items)))
        if not ok: continue
        stats["bookings_created"] += 1
        if codes and rng.random() < .4:
            if call("SELECT apply_coupon(%s,%s,%s)", (uid, b, rng.choice(codes)))[0]: stats["coupons_applied"] += 1
        x = rng.random()
        if x < .08:
            call("SELECT cancel_pending_booking(%s,%s)", (uid, b)); stats["cancelled_unpaid"] += 1; continue
        if x < .16: stats["left_pending"] += 1; continue
        with conn.cursor() as c:
            c.execute("SELECT total_amount FROM booking WHERE booking_id = %s", (b,)); total = int(c.fetchone()[0])
        w = rng.choice([0, 0, total//2//10000*10000, total])
        if w: call("SELECT wallet_deposit(%s,%s)", (uid, w))
        ok, gw = call("SELECT pay_booking(%s,%s,%s)", (uid, b, w))
        if not ok: continue
        if gw is not None:
            good = rng.random() < .92
            _, r = call("SELECT confirm_gateway_payment(%s,%s,%s)", (gw, "BNK" + str(rng.randint(10**11, 10**12-1)), good))
            stats["gateway_confirmed" if r else "gateway_failed"] += 1
        else: stats["wallet_paid"] += 1
        with conn.cursor() as c:
            c.execute("SELECT status FROM booking WHERE booking_id = %s", (b,)); st = c.fetchone()[0]
        if st == "confirmed" and rng.random() < .15:
            with conn.cursor() as c:
                c.execute("SELECT ticket_id FROM ticket WHERE booking_id = %s AND status = 'issued' LIMIT 1", (b,)); tk = c.fetchone()
            if tk and call("SELECT cancel_ticket(%s,%s)", (uid, tk[0]))[0]: stats["tickets_refunded"] += 1
        # --- probes that MUST be rejected
        if rng.random() < .10:
            with conn.cursor() as c:
                c.execute("""SELECT s.seat_number FROM ticket t JOIN trip_seat s USING (trip_seat_id)
                              WHERE t.booking_id = %s AND t.status IN ('reserved','issued') LIMIT 1""", (b,)); s = c.fetchone()
            if s:
                call("SELECT create_booking(%s,%s,%s::jsonb)", (uid, trip, json.dumps([{"passenger_id": plist[0], "seat_class_id": klass, "seat_number": s[0]}])), expect="SEAT_TAKEN")
        if rng.random() < .05:
            call("SELECT wallet_apply(%s,'payment',900000000000)", (uid,), expect="INSUFFICIENT_WALLET_BALANCE")
    print("  results:")
    for k in sorted(stats): print(f"    {k:<38}{stats[k]:>6}")
    if stats.get("UNEXPECTED_ERROR"): sys.exit("API phase produced unexpected errors")

# ======================================================================
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dsn", default="dbname=ticketing")
    ap.add_argument("--scale", type=float, default=1.0, help="1.0 = about 20k users, 3k trips, 90k bookings")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--api-bookings", type=int, default=400)
    args = ap.parse_args()
    rng = random.Random(args.seed); Faker.seed(args.seed); fk = Faker("fa_IR")
    t0 = time.time()
    with psycopg.connect(args.dsn) as conn:
        cur = conn.cursor()
        cur.execute("TRUNCATE " + ",".join(DATA_TABLES) + " RESTART IDENTITY CASCADE")
        for t in TRIGGER_TABLES: cur.execute(f"ALTER TABLE {t} DISABLE TRIGGER USER")
        conn.commit()
        try:
            print("Phase 1: bulk load (user triggers OFF, FKs/CHECKs ON)")
            bulk_load(conn, args, rng, fk)
            for t, c in IDENTITY:                         # keep sequences ahead of the loaded ids
                cur.execute(f"SELECT setval(pg_get_serial_sequence('{t}','{c}'), COALESCE((SELECT max({c}) FROM {t}), 1), (SELECT count(*) > 0 FROM {t}))")
            conn.commit()
        except Exception:
            conn.rollback(); raise
        finally:
            for t in TRIGGER_TABLES: cur.execute(f"ALTER TABLE {t} ENABLE TRIGGER USER")
            conn.commit(); print("User triggers re-enabled.")
        cur.execute("ANALYZE"); conn.commit()
        if args.api_bookings > 0:
            api_phase(conn, args, rng)
        cur.execute("REFRESH MATERIALIZED VIEW mv_daily_sales"); conn.commit()
        cur.execute("ANALYZE"); conn.commit()
    print(f"Done in {time.time()-t0:.0f}s.  Next: psql -d <db> -f sql/verify_data.sql")

if __name__ == "__main__":
    main()
