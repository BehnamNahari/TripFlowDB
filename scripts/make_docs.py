import argparse, collections, html, os, re, shutil, subprocess, sys
import psycopg

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
DOCS = os.path.join(ROOT, "docs")

DOMAINS = [
    ("identity", "Identity & Access", "#bfdbfe", ["app_user", "role", "user_role", "passenger", "login_attempt"],
     "Accounts, application roles, the saved-passenger list and the login lock-out log. Customers and staff share `app_user`; "
     "passengers are separate because a customer buys tickets for family and friends."),
    ("geo", "Geography & Providers", "#bbf7d0", ["city", "station", "provider", "vehicle", "route"],
     "Where journeys start and end and who operates them. Routes are directed (A to B and B to A are two rows). "
     "A trip's operator is reached through its vehicle, never stored twice (3NF)."),
    ("trips", "Trips & Inventory", "#fde68a", ["trip", "flight_trip", "train_trip", "bus_trip", "seat_class", "trip_seat", "trip_fare"],
     "A generalization: `trip` is the supertype, `flight_trip`, `train_trip` and `bus_trip` the subtypes. The composite foreign key "
     "(trip_id, trip_type) makes the subtypes disjoint without a trigger. `trip_seat` holds every physical seat and deliberately has no "
     "status column: availability is derived from `ticket`. `trip_fare` is the price grid."),
    ("booking", "Booking & Tickets", "#fbcfe8", ["booking", "ticket"],
     "The heart of the system. A booking carries the 15-minute payment hold; a ticket is one passenger on one trip. "
     "A partial unique index guarantees a seat has at most one active ticket, and a composite foreign key guarantees the seat belongs to the ticket's trip. "
     "Infants have no seat (`trip_seat_id` is NULL)."),
    ("money", "Payments, Wallet & Discounts", "#ddd6fe", ["payment", "wallet", "wallet_transaction", "coupon", "coupon_usage", "cancellation_policy", "refund"],
     "Money. A booking can have several payment attempts (wallet part + bank part). The wallet balance is backed by an append-only ledger. "
     "Cancellation penalties live in a data table, not in code."),
    ("service", "Feedback & Support", "#fed7aa", ["review", "support_case", "support_message"],
     "One review per booking (only by its owner, only after the trip). Support cases are named `support_case` to avoid confusion with travel tickets."),
    ("audit", "Audit", "#e5e7eb", ["audit_log"],
     "Append-only change history, range-partitioned by month. Filled by one generic trigger; passwords are never logged."),
]
VIEWS = ["v_trip_availability", "v_booking_funnel", "v_passenger_masked", "v_passenger_anonymous", "mv_daily_sales"]
ROLES = ["app_api", "support_agent", "analyst", "payment_gateway", "scheduler", "db_admin"]
PRIVS = ["SELECT", "INSERT", "UPDATE", "DELETE"]
DEL = {"a": "NO ACTION", "r": "RESTRICT", "c": "CASCADE", "n": "SET NULL", "d": "SET DEFAULT"}
TABLES = [t for d in DOMAINS for t in d[3]]
DOMAIN_OF = {t: d[0] for d in DOMAINS for t in d[3]}
COLOR_OF = {d[0]: d[2] for d in DOMAINS}


def short_type(t):
    t = t.replace("timestamp with time zone", "timestamptz").replace("timestamp without time zone", "timestamp")
    return t.replace("character varying", "varchar")


def clean_expr(s):
    s = re.sub(r"::[a-z_ ]+(\[\])?", "", s)
    s = re.sub(r"(\w+) = ANY \(ARRAY\[(.*?)\]\)", r"\1 IN (\2)", s)
    s = re.sub(r"\(\((.*)\)\)$", r"(\1)", s)
    return re.sub(r"\s+", " ", s).strip()


# ----------------------------------------------------------------------------- introspection
def load(conn):
    q = lambda sql, p=None: conn.execute(sql, p).fetchall()
    rel = {}
    for name, kind, comment in q("""SELECT c.relname, c.relkind, obj_description(c.oid, 'pg_class')
                                      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                                     WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition"""):
        rel[name] = dict(name=name, kind=kind, comment=comment, cols=[], pk=[], uniques=[], fks=[], checks=[], excludes=[],
                         indexes=[], triggers=[], policies=[], rls=False, access={}, enums={})
    for r in q("""SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull, pg_get_expr(d.adbin, d.adrelid),
                         col_description(c.oid, a.attnum), a.attidentity, c.relrowsecurity
                    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
                    LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
                   WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition
                   ORDER BY c.relname, a.attnum"""):
        t = rel[r[0]]; t["rls"] = r[7]
        default = "identity" if r[6] else (clean_expr(r[4]) if r[4] else "")
        t["cols"].append(dict(name=r[1], type=short_type(r[2]), notnull=r[3], default=default, comment=r[5]))
    for r in q("""SELECT conrelid::regclass::text, conname, contype, pg_get_constraintdef(oid), confrelid::regclass::text, confdeltype,
                         (SELECT array_agg(a.attname ORDER BY k.ord) FROM unnest(conkey) WITH ORDINALITY k(n, ord)
                            JOIN pg_attribute a ON a.attrelid = conrelid AND a.attnum = k.n),
                         (SELECT array_agg(a.attname ORDER BY k.ord) FROM unnest(confkey) WITH ORDINALITY k(n, ord)
                            JOIN pg_attribute a ON a.attrelid = confrelid AND a.attnum = k.n)
                    FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND conrelid <> 0 AND conparentid = 0"""):
        tab, name, typ, d, ref, deltype, cols, refcols = r
        if tab not in rel: continue
        t = rel[tab]
        if typ == "p": t["pk"] = cols
        elif typ == "u": t["uniques"].append(dict(name=name, cols=cols))
        elif typ == "f": t["fks"].append(dict(name=name, cols=cols, ref=ref, refcols=refcols, on_delete=DEL[deltype]))
        elif typ == "c":
            t["checks"].append(dict(name=name, text=clean_expr(re.sub(r"^CHECK ", "", d))))
            m = re.fullmatch(r"CHECK \(+(\w+) = ANY \(ARRAY\[(.*)\]\)\)+", d)      # pure list check only
            if m: t["enums"][m.group(1)] = re.findall(r"'([^']*)'", m.group(2))
        elif typ == "x": t["excludes"].append(dict(name=name, text=clean_expr(d)))
    for r in q("""SELECT t.relname, pg_get_indexdef(i.indexrelid)
                    FROM pg_index i JOIN pg_class t ON t.oid = i.indrelid JOIN pg_namespace n ON n.oid = t.relnamespace
                    JOIN pg_class ic ON ic.oid = i.indexrelid
                   WHERE n.nspname = 'public' AND NOT ic.relispartition AND NOT t.relispartition
                     AND NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conindid = i.indexrelid)
                   ORDER BY t.relname, ic.relname"""):
        if r[0] in rel: rel[r[0]]["indexes"].append(re.sub(r"public\.", "", r[1]).replace("CREATE ", "", 1))
    for r in q("""SELECT c.relname, pg_get_triggerdef(t.oid) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
                   WHERE NOT t.tgisinternal AND t.tgparentid = 0 ORDER BY c.relname, t.tgname"""):
        if r[0] not in rel: continue
        m = re.search(r"TRIGGER (\w+) (BEFORE|AFTER|INSTEAD OF) (.*?) ON .*?EXECUTE FUNCTION (\w+)\(", r[1], re.S)
        if m:
            extra = " (deferred constraint trigger)" if "DEFERRABLE" in r[1] else ""
            rel[r[0]]["triggers"].append((m.group(1), f"{m.group(2)} {m.group(3)}{extra}", m.group(4)))
    for r in q("SELECT tablename, policyname, roles, cmd, qual, with_check FROM pg_policies WHERE schemaname = 'public' ORDER BY 1, 2"):
        if r[0] in rel:
            rel[r[0]]["policies"].append(dict(name=r[1], roles=[str(x) for x in r[2]], cmd=r[3],
                                              using=clean_expr(r[4]) if r[4] else None, check=clean_expr(r[5]) if r[5] else None))
    # access matrix
    for name, t in rel.items():
        for role in ROLES:
            parts = []
            for p in PRIVS:
                full = conn.execute("SELECT has_table_privilege(%s, %s, %s)", (role, f"public.{name}", p)).fetchone()[0]
                if full: parts.append(p)
                else:
                    cols = [c["name"] for c in t["cols"] if p != "DELETE" and conn.execute(
                        "SELECT has_column_privilege(%s, %s, %s, %s)", (role, f"public.{name}", c["name"], p)).fetchone()[0]]
                    if cols: parts.append(f"{p}({', '.join(cols)})" if len(cols) < len(t["cols"]) else p)
            t["access"][role] = parts
    funcs = []
    for r in q("""SELECT n.nspname, p.proname, pg_get_function_identity_arguments(p.oid), pg_get_function_result(p.oid), p.prosecdef,
                         obj_description(p.oid, 'pg_proc'), p.oid
                    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                   WHERE n.nspname IN ('public','api') AND p.prokind = 'f'
                     AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e')
                   ORDER BY n.nspname, p.proname"""):
        execs = [role for role in ROLES if conn.execute("SELECT has_function_privilege(%s, %s, 'EXECUTE')", (role, r[6])).fetchone()[0]]
        funcs.append(dict(schema=r[0], name=r[1], args=r[2], result=r[3], definer=r[4], comment=r[5], execs=execs))
    return rel, funcs


def edges_of(rel):
    out = []
    for name in TABLES:
        t = rel[name]; keyset = [set(t["pk"])] + [set(u["cols"]) for u in t["uniques"]]
        nn = {c["name"]: c["notnull"] for c in t["cols"]}
        for fk in t["fks"]:
            if fk["ref"] not in rel or fk["ref"] not in TABLES: continue
            out.append(dict(parent=fk["ref"], child=name, cols=fk["cols"], refcols=fk["refcols"], on_delete=fk["on_delete"],
                            optional=not all(nn[c] for c in fk["cols"]), one_to_one=set(fk["cols"]) in keyset))
    return out


# ----------------------------------------------------------------------------- Graphviz
def node_html(t, color, rel, stub=False):
    n = html.escape(t)
    if stub:
        return f'<<TABLE BORDER="0" CELLBORDER="1" CELLSPACING="0" CELLPADDING="5"><TR><TD BGCOLOR="#f1f5f9"><FONT COLOR="#64748b"><I>{n}</I></FONT></TD></TR></TABLE>>'
    r = rel[t]; fkcols = {c for fk in r["fks"] for c in fk["cols"]}; ucols = {c for u in r["uniques"] if len(u["cols"]) == 1 for c in u["cols"]}
    rows = [f'<TR><TD COLSPAN="3" BGCOLOR="{color}"><B>{n}</B></TD></TR>']
    for c in r["cols"]:
        marks = [m for m, on in (("PK", c["name"] in r["pk"]), ("FK", c["name"] in fkcols), ("UQ", c["name"] in ucols)) if on]
        nm = html.escape(c["name"]); nm = f"<B>{nm}</B>" if c["name"] in r["pk"] else nm
        nm = nm if c["notnull"] else f"<I>{nm}</I>"
        rows.append(f'<TR><TD ALIGN="LEFT" PORT="c_{c["name"]}">{nm}</TD><TD ALIGN="LEFT"><FONT COLOR="#64748b" POINT-SIZE="10">{html.escape(c["type"])}</FONT></TD>'
                    f'<TD ALIGN="LEFT" PORT="r_{c["name"]}"><FONT POINT-SIZE="9" COLOR="#334155">{" ".join(marks) or "&#160;"}</FONT></TD></TR>')
    return '<<TABLE BORDER="0" CELLBORDER="1" CELLSPACING="0" CELLPADDING="3" BGCOLOR="white">' + "".join(rows) + "</TABLE>>"


def dot_edge(e, stubs=()):
    tail = "teeodot" if e["optional"] else "teetee"
    head = "teeodot" if e["one_to_one"] else "crowodot"
    src = f'"{e["parent"]}"' if e["parent"] in stubs else f'"{e["parent"]}":"r_{e["refcols"][0]}":e'
    dst = f'"{e["child"]}"' if e["child"] in stubs else f'"{e["child"]}":"c_{e["cols"][0]}":w'
    return f'  {src} -> {dst} [dir=both arrowtail={tail} arrowhead={head} color="#475569" penwidth=1.1 arrowsize=0.8];'


def build_dot(rel, edges, full, stubs, domains, title, rankdir="LR"):
    L = ["digraph ERD {", f'  graph [rankdir={rankdir} fontname="Helvetica" fontsize=22 labelloc=t label="{title}" nodesep=0.35 ranksep=1.3 pad=0.4 splines=spline compound=true];',
         '  node [shape=plain fontname="Helvetica" fontsize=11];', '  edge [fontname="Helvetica" fontsize=9];']
    for d in domains:
        inside = [t for t in d[3] if t in full]
        if not inside: continue
        L.append(f'  subgraph "cluster_{d[0]}" {{ label="{d[1]}" fontsize=15 fontname="Helvetica-Bold" style="rounded,filled" fillcolor="{d[2]}33" color="{d[2]}" penwidth=2;')
        for t in inside: L.append(f'    "{t}" [label={node_html(t, d[2], rel)}];')
        L.append("  }")
    for t in stubs: L.append(f'  "{t}" [label={node_html(t, "#e2e8f0", rel, stub=True)}];')
    for e in edges: L.append(dot_edge(e, set(stubs)))
    L.append("}")
    return "\n".join(L)


def render(dot_src, base):
    os.makedirs(os.path.dirname(base), exist_ok=True)
    open(base + ".dot", "w").write(dot_src)
    for fmt, extra in (("svg", []), ("png", ["-Gdpi=110"])):
        subprocess.run(["dot", f"-T{fmt}", *extra, base + ".dot", "-o", f"{base}.{fmt}"], check=True)
    os.remove(base + ".dot")


def make_images(rel, edges):
    d = os.path.join(DOCS, "erd")
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    render(build_dot(rel, edges, set(TABLES), [], DOMAINS, "Online Ticketing Database: complete ERD (PK bold, FK, UQ; italic = nullable)"), os.path.join(d, "erd_full"))
    for dom in DOMAINS:
        full = set(dom[3]); es = [e for e in edges if e["parent"] in full or e["child"] in full]
        stubs = sorted({x for e in es for x in (e["parent"], e["child"])} - full)
        render(build_dot(rel, es, full, stubs, [dom], f"{dom[1]}   (grey boxes = tables of other domains)"), os.path.join(d, f"erd_{dom[0]}"))
    # domain overview
    L = ['digraph O { graph [rankdir=LR fontname="Helvetica" fontsize=22 labelloc=t label="Domain overview (arrows: parent to child, label = number of foreign keys)" pad=0.4 nodesep=0.5 ranksep=1.1];',
         '  node [shape=box style="rounded,filled" fontname="Helvetica" fontsize=13 margin="0.2,0.12"]; edge [fontname="Helvetica" fontsize=10 color="#475569"];']
    for dom in DOMAINS:
        L.append(f'  "{dom[0]}" [fillcolor="{dom[2]}" label=<<B>{html.escape(dom[1])}</B><BR/><FONT POINT-SIZE="10">{"<BR/>".join(html.escape(t) for t in dom[3])}</FONT>>];')
    cnt = collections.Counter((DOMAIN_OF[e["parent"]], DOMAIN_OF[e["child"]]) for e in edges if DOMAIN_OF[e["parent"]] != DOMAIN_OF[e["child"]])
    for (a, b), n in cnt.items(): L.append(f'  "{a}" -> "{b}" [label="{n}"];')
    L.append("}")
    render("\n".join(L), os.path.join(d, "erd_overview"))


# ----------------------------------------------------------------------------- Mermaid
def mtype(t):
    t = re.sub(r"\(.*\)", "", t.lower()); return t.replace(" ", "_")


def mermaid(rel, edges, dom):
    full = dom[3]; es = [e for e in edges if e["parent"] in full or e["child"] in full]
    others = sorted({x for e in es for x in (e["parent"], e["child"])} - set(full))
    L = ["```mermaid", "erDiagram"]
    for e in es:
        left = "|o" if e["optional"] else "||"; right = "o|" if e["one_to_one"] else "o{"
        L.append(f'    {e["parent"]} {left}--{right} {e["child"]} : "{",".join(e["cols"])}"')
    for t in full:
        r = rel[t]; fk = {c for f in r["fks"] for c in f["cols"]}; uq = {c for u in r["uniques"] if len(u["cols"]) == 1 for c in u["cols"]}
        L.append(f"    {t} {{")
        for c in r["cols"]:
            keys = [k for k, on in (("PK", c["name"] in r["pk"]), ("FK", c["name"] in fk), ("UK", c["name"] in uq)) if on]
            note = f' "{" / ".join(r["enums"][c["name"]])}"' if c["name"] in r["enums"] else ""
            L.append(f'        {mtype(c["type"])} {c["name"]}{" " + ", ".join(keys) if keys else ""}{note}')
        L.append("    }")
    L.append("```")
    return "\n".join(L)


def mermaid_overview(edges):
    L = ["```mermaid", "flowchart LR"]
    for d in DOMAINS: L.append(f'    {d[0]}["<b>{d[1]}</b><br/>{"<br/>".join(d[3])}"]')
    cnt = collections.Counter((DOMAIN_OF[e["parent"]], DOMAIN_OF[e["child"]]) for e in edges if DOMAIN_OF[e["parent"]] != DOMAIN_OF[e["child"]])
    for (a, b), n in cnt.items(): L.append(f'    {a} -->|"{n} FK"| {b}')      # computed from the real foreign keys
    L.append("```"); return "\n".join(L)


# ----------------------------------------------------------------------------- Markdown
def esc(s): return (s or "").replace("|", "\\|").replace("\n", " ")


def table_section(rel, name, level="###"):
    t = rel[name]; out = [f"{level} `{name}`", "", t["comment"] or "", ""]
    if t["kind"] in ("r", "p"): out += [f"**Domain:** {next(d[1] for d in DOMAINS if name in d[3])}", ""]
    fkmap = collections.defaultdict(list)
    for fk in t["fks"]:
        tgt = f"{fk['ref']}({', '.join(fk['refcols'])})"
        for c in fk["cols"]: fkmap[c].append(("composite FK -> " if len(fk["cols"]) > 1 else "FK -> ") + tgt)
    uq = {c for u in t["uniques"] if len(u["cols"]) == 1 for c in u["cols"]}
    out += ["| Column | Type | Null | Default | Key | Allowed values | Description |", "|---|---|:-:|---|---|---|---|"]
    for c in t["cols"]:
        key = "; ".join((["PK"] if c["name"] in t["pk"] else []) + fkmap.get(c["name"], []) + (["UNIQUE"] if c["name"] in uq else []))
        vals = ", ".join(f"`{v}`" for v in t["enums"].get(c["name"], []))
        out.append(f"| `{c['name']}` | {c['type']} | {'NOT NULL' if c['notnull'] else 'null'} | {esc(c['default']) or ''} | {key} | {vals} | {esc(c['comment'])} |")
    out.append("")
    if len(t["pk"]) > 1: out += [f"**Composite primary key:** ({', '.join(t['pk'])})", ""]
    multi = [u for u in t["uniques"] if len(u["cols"]) > 1]
    cons = [f"UNIQUE ({', '.join(u['cols'])})" for u in multi]
    cons += [f"FOREIGN KEY ({', '.join(f['cols'])}) -> {f['ref']}({', '.join(f['refcols'])}) ON DELETE {f['on_delete']}" for f in t["fks"] if len(f["cols"]) > 1]
    cons += [f"CHECK {c['text']}" for c in t["checks"]] + [f"EXCLUDE {x['text'].replace('EXCLUDE USING', 'USING')}" for x in t["excludes"]]
    if cons: out += ["**Constraints**", ""] + [f"- `{c}`" for c in cons] + [""]
    single = [f for f in t["fks"] if len(f["cols"]) == 1]
    if single: out += ["**Foreign-key delete rules**", ""] + [f"- `{f['cols'][0]}` -> `{f['ref']}`: ON DELETE {f['on_delete']}" for f in single] + [""]
    if t["indexes"]: out += ["**Indexes** (besides primary / unique keys)", ""] + [f"- `{i}`" for i in t["indexes"]] + [""]
    if t["triggers"]: out += ["**Triggers**", ""] + [f"- `{n}`: {when} -> `{fn}()`" for n, when, fn in t["triggers"]] + [""]
    out += [f"**Access** (Row-Level Security: {'ENABLED' if t['rls'] else 'not used'})", "", "| Role | Privileges | Rows visible |", "|---|---|---|"]
    for role in ROLES:
        privs = t["access"][role]
        if role == "db_admin": out.append("| `db_admin` | everything (member of the owner role) | all rows |"); continue
        if not privs: out.append(f"| `{role}` | none | n/a |"); continue
        rows = "all"
        if t["rls"]:
            ps = [p for p in t["policies"] if role in p["roles"]]
            rows = "; ".join(f"{p['cmd']}: " + ("all rows" if (p["using"] or p["check"]) in ("true", "(true)") else f"`{p['using'] or p['check']}`") for p in ps) or "none (no policy)"
        out.append(f"| `{role}` | {esc(', '.join(privs))} | {esc(rows)} |")
    out.append("")
    return out


def dictionary(rel, funcs):
    L = ["# Data Dictionary", "",
         "> **Generated** from the live database by `scripts/make_docs.py`; descriptions come from `sql/comments.sql` (stored in the database as `COMMENT ON`). "
         "Do not edit by hand: change `comments.sql` and run `make docs`.", "",
         "## Conventions", "",
         "| Topic | Convention |", "|---|---|",
         "| Keys | Surrogate `BIGINT GENERATED ALWAYS AS IDENTITY` primary keys named `<table>_id`; join tables use composite keys. |",
         "| Money | `NUMERIC(14,0)` in **Rial**. Never floating point. |",
         "| Time | `TIMESTAMPTZ` (stored in UTC). Reports convert with `AT TIME ZONE 'Asia/Tehran'`. |",
         "| Status columns | `TEXT` with a `CHECK ... IN (...)` list (easier to change than `ENUM`); the allowed values are listed below. |",
         "| Deletion | Accounts are soft-deleted (`status`/`deleted_at`). Bookings, tickets, payments, refunds, wallets, ledger and audit rows can never be deleted. |",
         "| Audit columns | `created_at`, `updated_at` (maintained by trigger) on the main tables. |",
         "| Marks in diagrams | **bold** = primary key, *italic* = nullable column, `FK` foreign key, `UQ` unique. |",
         "| Business rules | `BR1`..`BR13` are explained in `BUSINESS_RULES.md`. |", ""]
    L += ["## Domains and tables", "", "| Domain | Tables | What it covers |", "|---|---|---|"]
    for d in DOMAINS: L.append(f"| {d[1]} | {', '.join('`' + t + '`' for t in d[3])} | {esc(d[4])} |")
    L += ["", f"Totals: **{len(TABLES)} tables** (plus monthly partitions of `audit_log`), **{len(VIEWS) - 1} views**, **1 materialized view**, "
              f"**{len([f for f in funcs if f['schema'] == 'api'])} API functions**, **{len([f for f in funcs if f['schema'] == 'public'])} internal functions and trigger functions**.", ""]
    for d in DOMAINS:
        L += [f"## {d[1]}", "", d[4], ""]
        for t in d[3]: L += table_section(rel, t)
    L += ["## Views and materialized view", ""]
    for v in VIEWS: L += table_section(rel, v)
    L += ["## Function reference", "",
          "Application roles call only the `api` schema. The `public` functions are the core logic and are executable by owners / machine roles only. "
          "**Definer** = runs with the owner's rights and pins its `search_path`.", ""]
    groups = [("API functions (schema `api`): the only door for the application", lambda f: f["schema"] == "api"),
              ("Core logic and jobs (schema `public`)", lambda f: f["schema"] == "public" and f["result"] != "trigger" and not f["name"].startswith("trg_")),
              ("Trigger functions", lambda f: f["schema"] == "public" and (f["result"] == "trigger"))]
    for title, pred in groups:
        L += [f"### {title}", "", "| Function | Returns | Definer | Executable by | Description |", "|---|---|:-:|---|---|"]
        for f in [f for f in funcs if pred(f)]:
            L.append(f"| `{f['schema']}.{f['name']}({esc(f['args'])})` | `{esc(f['result'])}` | {'yes' if f['definer'] else ''} | {', '.join(f['execs']) or 'owner only'} | {esc(f['comment'])} |")
        L.append("")
    return "\n".join(L)


def relationship_table(edges):
    L = ["| Parent | Child | Foreign key | Cardinality | On parent delete |", "|---|---|---|---|---|"]
    for e in sorted(edges, key=lambda e: (DOMAIN_OF[e["child"]], e["child"], e["parent"])):
        card = ("1 : 0..1" if e["one_to_one"] else "1 : 0..N") if not e["optional"] else ("0..1 : 0..1" if e["one_to_one"] else "0..1 : 0..N")
        L.append(f"| `{e['parent']}` | `{e['child']}` | `{', '.join(e['cols'])}` | {card} | {e['on_delete']} |")
    return "\n".join(L)


def erd_md(rel, edges):
    L = ["# Entity-Relationship Diagrams", "",
         "> **Generated** from the live database by `scripts/make_docs.py`, so the diagrams always match the real schema. "
         "Images are in `docs/erd/` (SVG scales without loss; open it in a browser to zoom).", "",
         "## How to read the diagrams", "",
         "* **Bold** column = primary key; *italic* = nullable; `FK` foreign key; `UQ` unique.",
         "* Crow's-foot notation. At the parent end: a double bar = exactly one, bar + circle = zero or one. At the child end: crow's foot + circle = zero or many, bar + circle = zero or one (1:1 / subtype).",
         "* Mermaid blocks below render directly on GitHub; the PNG/SVG images are the polished versions.", "",
         "## 1. Overview of the domains", "", "![Domain overview](erd/erd_overview.png)", "", mermaid_overview(edges), "",
         "## 2. Complete ERD", "",
         "All 30 tables. SVG (zoomable): [erd/erd_full.svg](erd/erd_full.svg)", "", "[![Complete ERD](erd/erd_full.png)](erd/erd_full.svg)", ""]
    for i, dom in enumerate(DOMAINS, 3):
        L += [f"## {i}. {dom[1]}", "", dom[4], "", f"![{dom[1]}](erd/erd_{dom[0]}.png)", "", "<details><summary>Mermaid version (renders on GitHub)</summary>", "", mermaid(rel, edges, dom), "", "</details>", ""]
    L += [f"## {len(DOMAINS) + 3}. Relationship table", "", "Every foreign key of the schema. Cardinality is read parent : child.", "", relationship_table(edges), "",
          "### Design notes that the diagram cannot show", "",
          "* **Composite foreign keys** carry business rules: `ticket (trip_seat_id, trip_id) -> trip_seat` (the seat belongs to the ticket's trip), "
          "`flight_trip / train_trip / bus_trip (trip_id, trip_type) -> trip` (disjoint subtypes), `review` and `coupon_usage (booking_id, user_id) -> booking` (only the owner).",
          "* **Not drawn as relationships**: `audit_log.record_id` (generic, points at any table), `wallet_transaction.related_*` are real FKs and are drawn.",
          "* `audit_log` is range-partitioned by month; its partitions are omitted.", ""]
    return "\n".join(L)


TECH = {
    "Q01": "function call, scalar subqueries", "Q02": "multi-table JOIN, GROUP BY, date range", "Q03": "CTE, window LAG, growth %",
    "Q04": "FILTER, LEFT JOIN, HAVING", "Q05": "DENSE_RANK over aggregate", "Q06": "NTILE, window over aggregate",
    "Q07": "running total, moving average (ROWS frame)", "Q08": "DISTINCT ON, RANK PARTITION BY", "Q09": "view join, HAVING arithmetic",
    "Q10": "JOIN USING, aggregation", "Q11": "bool_or, FILTER pivot", "Q12": "anti-join NOT EXISTS, correlated subquery",
    "Q13": "window share of group", "Q14": "window share of group", "Q15": "percentile_cont ordered-set aggregate",
    "Q16": "FILTER percentages by week", "Q17": "correlated EXISTS inside FILTER", "Q18": "LAG per partition, HAVING",
    "Q19": "self-join on two legs, NOT EXISTS", "Q20": "WITH RECURSIVE graph walk, array path", "Q21": "LATERAL aggregate",
    "Q22": "ROLLUP subtotals", "Q23": "corr() statistics", "Q24": "two CTEs, LEFT JOIN USING", "Q25": "JSONB operators, partitioned table",
    "Q26": "FULL JOIN of two CTEs", "Q27": "top-N per group with LATERAL + LIMIT", "Q28": "OLTP lookup, GROUP BY on PK"}


def query_catalog():
    qs, cur = [], None
    for line in open(os.path.join(ROOT, "sql", "queries.sql"), encoding="utf-8"):
        m = re.match(r"-- (Q\d+) \| (.*)", line)
        if m: qs.append((m.group(1), m.group(2).strip()))
    times = {}
    p = os.path.join(DOCS, "benchmarks", "scan_results.txt")
    if os.path.exists(p):
        for line in open(p, encoding="utf-8"):
            m = re.match(r"^(Q\d+)\s+([\d.]+)\s+(\d+)\s", line)
            if m: times[m.group(1)] = (m.group(2), m.group(3))
    L = ["# Query Catalog", "", "The 28 queries of `sql/queries.sql`. Times are the median of 5 runs on the demo database "
         "(about 105k tickets, PostgreSQL 16, one small machine); compare ratios, not absolute values.", "",
         "| # | Business question | SQL techniques | ms | rows |", "|---|---|---|---:|---:|"]
    for qid, title in qs:
        ms, n = times.get(qid, ("", ""))
        L.append(f"| {qid} | {esc(title)} | {TECH.get(qid, '')} | {ms} | {n} |")
    return "\n".join(L) + "\n"


WALK_NOTES = {
 "0": "A superuser creates a demo coupon and prepares a few handles. Nothing here is visible to customers.",
 "1": "`api.register_user` hashes the password with bcrypt **inside the database**. `api.login` returns the user id for the right password and `NULL` for a wrong one (it never says which part was wrong). The API then declares who is calling with `set_config('app.user_id', ...)`; from now on Row-Level Security filters every read.",
 "2": "Three passengers are saved: an adult, a child and an infant. The policy `p_passenger_api` only lets the customer insert passengers owned by themselves.",
 "3": "The first query browses the trips the customer could take (readable reference tables). `api.search_trips` is the public search: provider, times, lowest adult price and free seats.",
 "4": "`api.create_booking` locks the seats (`FOR UPDATE`), derives each passenger category **from the birth date on the travel date**, prices each ticket by category and starts the **15-minute payment hold**. The infant gets no seat (`(no seat)`) and a reduced fare.",
 "5": "The coupon gives 10 percent, capped at 5,000,000 Rial. The `payment_gateway` role then credits the wallet (as if the bank confirmed a top-up). `api.pay_booking` pays the full total from the wallet, so `NULL` means no gateway payment is needed: the booking is `confirmed`, tickets get numbers, and the ledger shows `deposit` and `payment` with the running `balance_after`.",
 "6": "Cancelling the adult ticket more than 72 hours before departure costs a 10 percent penalty (`cancellation_policy`). The refund is the adult's **share of what was really paid after the coupon** times 90 percent, credited to the wallet at once.",
 "7": "The expected refusals: with no `WHERE` clause only the customer's own booking is visible (RLS); a direct `UPDATE` of the wallet, reading `password_hash`, calling the internal `wallet_deposit` and deleting tickets are all rejected with `permission denied`.",
 "8": "Support sees every booking, but passengers only through the masked view (first 3 and last 2 digits of the national id). The raw table is closed to them.",
 "9": "Analysts get aggregates and an anonymised passenger view (age bands). Personal columns such as `email` are closed.",
 "10": "The scheduler's reconciliation finds no wallet out of balance, and the DBA reads the **audit trail** of the booking: INSERT, two UPDATEs and the final confirmation, each with the acting user id.",
}


def walkthrough():
    path = os.path.join(DOCS, "walkthrough_output.txt")
    if not os.path.exists(path): return None
    raw = open(path, encoding="utf-8").read()
    noise = re.compile(r"^(SET|RESET|INSERT \d+ \d+|UPDATE \d+|Pager usage is off\.|Null display is .*|Demo finished\.)$")
    lines = [l for l in raw.split("\n") if not noise.match(l)]
    parts = re.split(r"^#### (\d+)\. (.*) ####$", "\n".join(lines), flags=re.M)
    out = ["# End-to-end walkthrough", "",
           "> The output below is the **real output** of `sql/demo_walkthrough.sql` on the demo database (about 105,000 tickets). "
           "Ids, dates and random values differ on every run. The `ERROR` lines in steps 7, 8 and 9 are intentional: they prove what each role cannot do.", "",
           "Run it yourself:", "", "```bash", "psql -d ticketing -f sql/demo_walkthrough.sql", "```", "",
           "The script plays six roles with `SET ROLE`: `app_api` (the customer-facing service), `payment_gateway`, `support_agent`, `analyst`, `scheduler` and `db_admin`.", ""]
    for i in range(1, len(parts), 3):
        num, title, body = parts[i], parts[i + 1], parts[i + 2].strip("\n")
        out += [f"## Step {num}. {title}", "", WALK_NOTES.get(num, ""), "", "```text", body, "```", ""]
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--dsn", default="dbname=ticketing"); ap.add_argument("--no-images", action="store_true")
    a = ap.parse_args()
    if not a.no_images and not shutil.which("dot"): sys.exit("Graphviz 'dot' not found (apt install graphviz / brew install graphviz); or use --no-images")
    with psycopg.connect(a.dsn, autocommit=True) as conn:
        rel, funcs = load(conn)
    missing = [(t, c["name"]) for t in TABLES + VIEWS for c in rel[t]["cols"] if not c["comment"]] + [t for t in TABLES + VIEWS if not rel[t]["comment"]]
    missing += [f["name"] for f in funcs if not f["comment"]]
    if missing: sys.exit(f"Missing COMMENTs (run sql/comments.sql): {missing[:10]}")
    edges = edges_of(rel)
    os.makedirs(DOCS, exist_ok=True)
    if not a.no_images: make_images(rel, edges)
    open(os.path.join(DOCS, "DATA_DICTIONARY.md"), "w", encoding="utf-8").write(dictionary(rel, funcs))
    open(os.path.join(DOCS, "ERD.md"), "w", encoding="utf-8").write(erd_md(rel, edges))
    open(os.path.join(DOCS, "QUERY_CATALOG.md"), "w", encoding="utf-8").write(query_catalog())
    w = walkthrough()
    if w: open(os.path.join(DOCS, "WALKTHROUGH.md"), "w", encoding="utf-8").write(w)
    cols = sum(len(rel[t]["cols"]) for t in TABLES)
    print(f"docs generated: {len(TABLES)} tables, {cols} columns, {len(edges)} relationships, {len(funcs)} functions")


if __name__ == "__main__":
    main()
