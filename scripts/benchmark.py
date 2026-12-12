import argparse, json, os, re, statistics, sys
import psycopg

def load_queries(path):
    out, cur = [], None
    for line in open(path, encoding="utf-8"):
        m = re.match(r"-- (Q\d+) \| (.*)", line)
        if m:
            cur = {"id": m.group(1), "title": m.group(2).strip(), "sql": []}; out.append(cur)
        elif cur is not None and not line.startswith("--"):
            cur["sql"].append(line)
    for q in out: q["sql"] = "".join(q["sql"]).strip().rstrip(";")
    return out

def plan_nodes(node, acc):
    acc.append(node)
    for ch in node.get("Plans", []): plan_nodes(ch, acc)
    return acc

def measure(conn, sql, runs=7, warm=2):
    """returns (median_ms, plan_summary, shared_buffers_hit+read)"""
    times, last = [], None
    for i in range(warm + runs):
        with conn.cursor() as c:
            c.execute("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql)
            doc = c.fetchone()[0][0]
        if i >= warm: times.append(doc["Execution Time"])
        last = doc
    nodes = plan_nodes(last["Plan"], [])
    scans = []
    for n in nodes:
        t = n["Node Type"]
        if "Scan" in t:
            idx = n.get("Index Name")
            scans.append(f"{t.replace(' Scan','')}:{n.get('Relation Name', '')}" + (f"({idx})" if idx else ""))
    p = last["Plan"]
    bufs = p.get("Shared Hit Blocks", 0) + p.get("Shared Read Blocks", 0)
    return statistics.median(times), scans, bufs

def scan(conn, args):
    qs = load_queries(args.file)
    print(f"{'query':<6}{'median ms':>11}{'rows':>8}  title")
    rows = []
    for q in qs:
        try:
            ms, scans, bufs = measure(conn, q["sql"], runs=args.runs)
            with conn.cursor() as c:
                c.execute(q["sql"]); n = len(c.fetchall())
        except Exception as e:
            conn.rollback(); print(f"{q['id']:<6}{'ERROR':>11}{'':>8}  {q['title']}\n      {e}"); continue
        rows.append((q["id"], ms, n, q["title"], bufs))
        print(f"{q['id']:<6}{ms:>11.1f}{n:>8}  {q['title'][:80]}")
    print("\nSlowest 8:")
    for r in sorted(rows, key=lambda r: -r[1])[:8]:
        print(f"  {r[0]}  {r[1]:>8.1f} ms  buffers={r[4]:>8,}  {r[3][:70]}")

# ----------------------------------------------------------------------
# Experiments are defined in experiments.py-style dicts below.
# ----------------------------------------------------------------------
def experiments(conn, args):
    from experiments import EXPERIMENTS
    qmap = {q["id"]: q for q in load_queries(args.file)}
    results = []
    with conn.cursor() as c: c.execute("ANALYZE")
    for ex in EXPERIMENTS:
        sql = ex.get("sql") or qmap[ex["query"]]["sql"]
        print(f"\n=== {ex['id']}: {ex['title']}")
        for stmt in ex.get("setup_before", []):
            with conn.cursor() as c: c.execute(stmt)
        if ex.get("setup_before"):
            with conn.cursor() as c: c.execute("ANALYZE")
        before, sb, bb = measure(conn, sql, runs=args.runs)
        print(f"  before: {before:9.1f} ms   buffers={bb:>9,}   {' | '.join(sb)[:150]}")
        try:
            for stmt in ex["apply"]:
                with conn.cursor() as c: c.execute(stmt)
            with conn.cursor() as c: c.execute("ANALYZE")
            sql_after = ex.get("sql_after") or sql
            after, sa, ba = measure(conn, sql_after, runs=args.runs)
            print(f"  after : {after:9.1f} ms   buffers={ba:>9,}   {' | '.join(sa)[:150]}")
            # same answer? compare result sets (order-insensitive) when asked
            same = None
            if ex.get("compare", True):
                with conn.cursor() as c:
                    c.execute(f"SELECT * FROM ({sql}) a EXCEPT SELECT * FROM ({sql_after}) b"); d1 = c.fetchall()
                    c.execute(f"SELECT * FROM ({sql_after}) b EXCEPT SELECT * FROM ({sql}) a"); d2 = c.fetchall()
                same = not d1 and not d2
                print(f"  same result set: {same}")
            size = None
            if ex.get("size_sql"):
                with conn.cursor() as c: c.execute(ex["size_sql"]); size = c.fetchone()[0]
            results.append((ex["id"], ex["title"], before, after, bb, ba, size, same, " | ".join(sb), " | ".join(sa)))
        finally:
            for stmt in ex.get("cleanup", []):
                with conn.cursor() as c: c.execute(stmt)
            with conn.cursor() as c: c.execute("ANALYZE")
    f = lambda v: f"{v:.2f}" if v < 10 else f"{v:.1f}"
    print("\n\n| # | change | before (ms) | after (ms) | speed-up | buffers before -> after | extra size |")
    print("|---|---|---:|---:|---:|---|---|")
    for r in results:
        print(f"| {r[0]} | {r[1]} | {f(r[2])} | {f(r[3])} | **{r[2]/max(r[3], 0.001):.1f}x** | {r[4]:,} -> {r[5]:,} | {r[6] or '-'} |")
    if any(r[7] is False for r in results): sys.exit("A rewrite changed the result set!")

def plans(conn, args):
    """Full EXPLAIN (ANALYZE, BUFFERS) text, before and after, for the report."""
    from experiments import EXPERIMENTS
    qmap = {q["id"]: q for q in load_queries(args.file)}
    only = set(args.only.split(",")) if args.only else None
    def show(sql):
        with conn.cursor() as c:
            c.execute("EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON) " + sql)
            return "\n".join(r[0] for r in c.fetchall())
    with conn.cursor() as c: c.execute("ANALYZE")
    for ex in EXPERIMENTS:
        if only and ex["id"] not in only: continue
        sql = ex.get("sql") or qmap[ex["query"]]["sql"]
        print(f"\n{'=' * 100}\n{ex['id']}: {ex['title']}\n{'=' * 100}")
        try:
            for stmt in ex.get("setup_before", []):
                with conn.cursor() as c: c.execute(stmt)
            with conn.cursor() as c: c.execute("ANALYZE")
            show(sql)                                   # warm up
            print("\n--- BEFORE ---\n" + show(sql))
            for stmt in ex["apply"]:
                with conn.cursor() as c: c.execute(stmt)
            with conn.cursor() as c: c.execute("ANALYZE")
            sql_after = ex.get("sql_after") or sql
            show(sql_after)
            print("\n--- AFTER ---\n" + show(sql_after))
        finally:
            for stmt in ex.get("cleanup", []):
                with conn.cursor() as c: c.execute(stmt)
            with conn.cursor() as c: c.execute("ANALYZE")

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--dsn", default="dbname=ticketing")
    ap.add_argument("--file", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sql", "queries.sql"))
    ap.add_argument("--runs", type=int, default=7)
    ap.add_argument("--only", default="", help="plans mode: comma separated experiment ids, e.g. E2,E8")
    ap.add_argument("mode", choices=["scan", "experiments", "plans"])
    a = ap.parse_args()
    with psycopg.connect(a.dsn, autocommit=True) as conn:
        {"scan": scan, "experiments": experiments, "plans": plans}[a.mode](conn, a)
