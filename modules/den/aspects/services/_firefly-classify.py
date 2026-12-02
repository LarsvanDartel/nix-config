# firefly-classify — fills in missing Firefly III categories via an LLM.
import argparse
import csv
import datetime
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

FIREFLY_URL = os.environ["FIREFLY_URL"]
FIREFLY_HOST = os.environ["FIREFLY_HOST"]
OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions"
MODEL = os.environ["CLASSIFY_MODEL"]

AUTO_TAG = "auto-categorized"
REVIEW_TAG = "needs-review"
UNSURE = "UNSURE"
BATCH = 40
EXAMPLES = 80
INCOME = "Income"
SALARY = "Salary"
# Reimbursements: deposits per request, and how far back an expense may be.
DEPOSIT_BATCH = 10
WINDOW_DAYS = 120
CANDIDATES = 40
# Rabobank's payment request for several transactions: "<n> transacties".
MULTI = re.compile(r"\b(\d+) transacties\b")
MULTI_WINDOW_DAYS = 60
# Each PUT rewrites the account's running balances, one WAL sync per row.
WORKERS = 8

PROMPT = """\
You assign a category to each personal bank transaction of one person \
living in the Netherlands (Rabobank). Descriptions are often Dutch.

Pick exactly one category per transaction from the allowed list:
- Groceries: supermarkets, bakeries, butchers, markets.
- Food & Drinks: restaurants, cafes, bars, takeaway, canteens, vending \
machines, delivery apps.
- Transport: public transport, fuel, parking, car, bike, driving lessons.
- Shopping: goods, online or in a shop: electronics, clothing, \
household, drugstore, hairdresser, presents bought for others.
- Leisure: hobbies and going out: cinema, concerts, events, games, \
sport and sailing, holidays, flights, hotels.
- Bills: subscriptions, phone, hosting and domains, insurance, \
healthcare, taxes, fines, bank fees.
- Education: tuition, study association, books and courses for study.
- Salary: payroll from an employer.
- Income: other money earned or received: allowance (zakgeld), gifts, \
tutoring, coaching fees, benefits (zorgtoeslag), student finance (DUO), \
interest, prizes.
- Other: identifiable, but fits nothing else, such as donations.

A deposit that pays back something the person paid for (a payment \
request, Tikkie, an expense claim or declaratie, a shop refund) is not \
Income: it gets the category of what it paid for, e.g. "Eten amsterdam" \
is Food & Drinks and "Boodschappen" is Groceries. The exception is a \
club or employer repaying costs made while coaching or working: Income.

rabobank_code is the bank's transaction type: ba/bc card payment \
(bc contactless), ei/eb direct debit, id iDEAL web payment, \
ga cash withdrawal, sb salary, tb own-account transfer, \
bg/cb outgoing/incoming transfer.

Answer UNSURE rather than guess when the counterparty and description \
do not make the category clear, e.g. a payment request (Tikkie, \
betaalverzoek) from a person without a telling description. \
confidence is high when the counterparty alone settles it, medium when \
it is a reasonable reading, low otherwise.
"""

REIMBURSE_PROMPT = """\
Each deposit below may pay back part or all of one earlier expense of \
one person living in the Netherlands: a friend or relative settling a \
share through a payment request (Tikkie, betaalverzoek) or a transfer, \
or a club or employer repaying costs (declaratie, onkostenvergoeding). \
Descriptions are often Dutch.

For each deposit, pick the candidate expense it reimburses from its own \
candidate list, judging by what the descriptions name, the date \
(usually days to a few weeks after the expense) and the amount (often \
the expense split between several people). Answer 0 when no candidate \
clearly fits. Salary, government payments (Belastingdienst, DUO), \
interest, allowance and gifts are not reimbursements.

work_expense is true when a club or employer repays costs the person \
made while coaching or working for them, false otherwise.
"""


def firefly(method, path, body=None):
    req = urllib.request.Request(
        FIREFLY_URL + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={
            "Authorization": "Bearer " + os.environ["FIREFLY_TOKEN"],
            "Accept": "application/vnd.api+json",
            "Content-Type": "application/json",
            "Host": FIREFLY_HOST,
            "X-Forwarded-Proto": "https",
        },
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def paged(path):
    sep = "&" if "?" in path else "?"
    page = 1
    while True:
        data = firefly("GET", f"{path}{sep}limit=100&page={page}")
        yield from data["data"]
        if page >= data["meta"]["pagination"]["total_pages"]:
            return
        page += 1


def search(query):
    q = urllib.parse.quote(query)
    return paged(f"/api/v1/search/transactions?query={q}")


def counterparty(j):
    if j["type"] == "deposit":
        return j["source_id"], j["source_name"], j["source_iban"]
    return j["destination_id"], j["destination_name"], j["destination_iban"]


def describe(j):
    codes = [t for t in j["tags"] if len(t) == 2 and t.islower()]
    return {
        "id": int(j["transaction_journal_id"]),
        "type": j["type"],
        "date": j["date"][:10],
        "amount": j["amount"].rstrip("0").rstrip("."),
        "from": j["source_name"],
        "to": j["destination_name"],
        "counterparty_iban": counterparty(j)[2],
        "description": (j["description"] or "")[:240],
        "notes": (j["notes"] or "")[:240] or None,
        "rabobank_code": codes[0] if codes else None,
    }


DESCRIBED = (
    "id", "type", "date", "amount", "from", "to", "counterparty_iban",
    "description", "notes", "rabobank_code",
)


def history(journal, cache):
    """The category every earlier transaction with this counterparty shares.

    Needs three agreeing transactions: payment-request accounts (Tikkie,
    Betaalverzoek) mix everything and can agree by chance on two.
    Withdrawals only: a person sending money (allowance one month, a
    repayment the next) is no hint for the category.
    """
    if journal["type"] != "withdrawal":
        return None
    cp_id = counterparty(journal)[0]
    if cp_id not in cache:
        cats = []
        path = f"/api/v1/accounts/{cp_id}/transactions"
        for group in paged(path):
            for j in group["attributes"]["transactions"]:
                if j["category_name"]:
                    cats.append(j["category_name"])
        unanimous = len(cats) >= 3 and len(set(cats)) == 1
        cache[cp_id] = cats[0] if unanimous else None
    return cache[cp_id]


def examples():
    """Categorized transactions, one per counterparty, human-set first."""
    seen, human, auto = set(), [], []
    for group in search("has_any_category:true"):
        for j in group["attributes"]["transactions"]:
            key = counterparty(j)[1]
            if key in seen:
                continue
            seen.add(key)
            ex = describe(j) | {"category": j["category_name"]}
            del ex["id"]
            (auto if AUTO_TAG in j["tags"] else human).append(ex)
    return (human + auto)[:EXAMPLES]


def llm(system, user, item):
    """Ask for {"results": [item, ...]}; return them keyed by id."""
    schema = {
        "type": "object",
        "additionalProperties": False,
        "required": ["results"],
        "properties": {
            "results": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": False,
                    "required": list(item),
                    "properties": item,
                },
            }
        },
    }
    body = {
        "model": MODEL,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": json.dumps(user)},
        ],
        "response_format": {
            "type": "json_schema",
            "json_schema": {
                "name": "answer",
                "strict": True,
                "schema": schema,
            },
        },
        # Bank data: zero-data-retention endpoints only.
        "provider": {"zdr": True, "require_parameters": True},
    }
    req = urllib.request.Request(
        OPENROUTER_URL,
        data=json.dumps(body).encode(),
        headers={
            "Authorization": "Bearer " + os.environ["OPENROUTER_KEY"],
            "Content-Type": "application/json",
        },
    )
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=180) as resp:
                reply = json.load(resp)
            content = reply["choices"][0]["message"]["content"]
            results = json.loads(content)["results"]
            return {r["id"]: r for r in results}
        except urllib.error.HTTPError as e:
            msg = e.read().decode(errors="replace")[:500]
            if attempt == 3 or (e.code < 500 and e.code != 429):
                sys.exit(f"openrouter: HTTP {e.code}: {msg}")
            print(f"openrouter attempt {attempt + 1}: {msg}", file=sys.stderr)
            time.sleep(10 * (attempt + 1))
        except (urllib.error.URLError, KeyError, ValueError) as e:
            if attempt == 3:
                raise
            print(f"openrouter attempt {attempt + 1}: {e}", file=sys.stderr)
            time.sleep(10 * (attempt + 1))


CONFIDENCE = {"enum": ["high", "medium", "low"]}


def categorize(batch, categories, shots, unsure=True):
    """Answers keyed by journal id; asks again for ids the model skipped.

    The model now and then answers with a mistyped id, which would
    otherwise leave that transaction without an answer.
    """
    answers = {}
    for _ in range(3):
        todo = [
            j for j in batch
            if int(j["transaction_journal_id"]) not in answers
        ]
        if not todo:
            break
        if answers:
            print(f"re-asking {len(todo)} skipped", file=sys.stderr)
        asked = {int(j["transaction_journal_id"]) for j in todo}
        got = llm(PROMPT, {
            "categories": categories,
            "examples_already_categorized": shots,
            "transactions": [describe(j) for j in todo],
        }, {
            "id": {"type": "integer"},
            "category": {"enum": categories + ([UNSURE] if unsure else [])},
            "confidence": CONFIDENCE,
        })
        answers |= {k: v for k, v in got.items() if k in asked}
    return answers


REVIEW_FIELDS = [
    "id", "date", "amount", "counterparty", "description", "category",
]


def review_export(out):
    """needs-review transactions as CSV, category prefilled with a guess.

    Sorted by counterparty so that repeats sit together.
    """
    categories = sorted(
        c["attributes"]["name"] for c in paged("/api/v1/categories")
    )
    rows = [
        j for group in search(f"tag_is:{REVIEW_TAG}")
        for j in group["attributes"]["transactions"]
        if REVIEW_TAG in j["tags"] and not j["category_name"]
    ]
    guesses = {}
    shots = examples() if rows else []
    for i in range(0, len(rows), BATCH):
        guesses |= categorize(rows[i:i + BATCH], categories, shots, False)
    rows.sort(key=lambda j: (counterparty(j)[1] or "", j["date"]))
    w = csv.DictWriter(out, REVIEW_FIELDS, lineterminator="\n")
    w.writeheader()
    for j in rows:
        jid = int(j["transaction_journal_id"])
        sign = "-" if j["type"] == "withdrawal" else ""
        w.writerow({
            "id": jid,
            "date": j["date"][:10],
            "amount": sign + j["amount"].rstrip("0").rstrip("."),
            "counterparty": counterparty(j)[1],
            "description": j["description"],
            "category": guesses.get(jid, {}).get("category", ""),
        })


def review_import(src):
    """Set the category of each row that has one; empty rows stay queued."""
    categories = {
        c["attributes"]["name"].casefold(): c["attributes"]["name"]
        for c in paged("/api/v1/categories")
    }
    rows = [r for r in csv.DictReader(src) if r["category"].strip()]
    bad = [r for r in rows if r["category"].strip().casefold()
           not in categories]
    if bad:
        sys.exit("unknown category: " + ", ".join(
            f'{r["id"]} "{r["category"]}"' for r in bad))

    def one(r):
        gid, j, journals = journal(int(r["id"]))
        put_group(gid, [
            {"transaction_journal_id": int(t["transaction_journal_id"])}
            | ({
                "category_name":
                    categories[r["category"].strip().casefold()],
                "tags": [x for x in t["tags"] if x != REVIEW_TAG],
            } if t is j else {})
            for t in journals
        ])

    with ThreadPoolExecutor(WORKERS) as pool:
        list(pool.map(one, rows))
    print(f"categorized {len(rows)}", file=sys.stderr)


def day(s):
    return datetime.date.fromisoformat(s[:10])


def cents(amount):
    return round(float(amount) * 100)


def exact_subsets(cands, target, k, limit=50):
    """Up to `limit` k-element subsets of cands whose cents sum to target."""
    cands = sorted(cands, key=lambda e: -cents(e["amount"]))
    found = []

    def walk(start, k, rest, chosen):
        if len(found) >= limit:
            return
        if k == 0:
            if rest == 0:
                found.append(list(chosen))
            return
        for i in range(start, len(cands)):
            c = cents(cands[i]["amount"])
            if c > rest:
                continue
            if c * k < rest:
                break
            chosen.append(cands[i])
            walk(i + 1, k - 1, rest - c, chosen)
            chosen.pop()

    walk(0, k, target, [])
    return found


def multi_match(p, expenses):
    """The one set of n recent expenses a "<n> transacties" request sums to.

    Ties go to the set whose oldest expense is newest; a tie there is a
    coincidence of amounts, so nothing matches.
    """
    m = MULTI.search(p["description"] or "")
    if not m or not 1 < int(m.group(1)) <= 8:
        return None
    d = day(p["date"])
    window = datetime.timedelta(days=MULTI_WINDOW_DAYS)
    cands = [
        e for e in expenses
        if d - window <= day(e["date"]) <= d
        and cents(e["amount"]) <= cents(p["amount"])
    ]
    sets = exact_subsets(cands, cents(p["amount"]), int(m.group(1)))
    if not sets:
        return None
    age = sorted((max((d - day(e["date"])).days for e in s), i)
                 for i, s in enumerate(sets))
    if len(age) > 1 and age[0][0] == age[1][0]:
        return None
    return sets[age[0][1]]


def reimbursements(proposals):
    """Give a deposit that pays back expenses those expenses' categories.

    Every pending deposit except salary is tried: a "<n> transacties"
    request by exact sums, the rest by asking the LLM for one expense.
    """
    deposits = [
        p for p in proposals
        if p["type"] == "deposit" and p["category"] != SALARY
    ]
    if not deposits:
        return
    window = datetime.timedelta(days=WINDOW_DAYS)
    # Card payments can book days after a quick payment request.
    ahead = datetime.timedelta(days=3)
    start = min(day(p["date"]) for p in deposits) - window
    end = max(day(p["date"]) for p in deposits) + ahead
    proposed = {p["id"]: p["category"] for p in proposals}
    expenses = []
    path = f"/api/v1/transactions?type=withdrawal&start={start}&end={end}"
    for group in paged(path):
        for j in group["attributes"]["transactions"]:
            jid = int(j["transaction_journal_id"])
            cat = j["category_name"] or proposed.get(jid)
            expenses.append(describe(j) | {"category": cat})

    single = []
    for p in deposits:
        found = multi_match(p, expenses)
        if not found:
            single.append(p)
            continue
        p.update(
            reimburses=[
                {
                    "expense": e["id"],
                    "amount": e["amount"],
                    "category": e["category"] or p["category"],
                }
                for e in found
            ],
            source="reimbursement",
            confidence="high",
        )
        cats = {r["category"] for r in p["reimburses"]}
        p["category"] = cats.pop() if len(cats) == 1 else None

    for i in range(0, len(single), DEPOSIT_BATCH):
        batch = single[i:i + DEPOSIT_BATCH]
        items, allowed = [], {}
        for p in batch:
            d = day(p["date"])
            cands = sorted(
                (
                    e for e in expenses
                    if e["category"]
                    and d - window <= day(e["date"]) <= d + ahead
                    and float(e["amount"]) >= 0.95 * float(p["amount"])
                ),
                key=lambda e: abs((d - day(e["date"])).days),
            )[:CANDIDATES]
            allowed[p["id"]] = {e["id"]: e["category"] for e in cands}
            items.append({
                "deposit": {k: p[k] for k in DESCRIBED},
                "candidates": cands,
            })
        answers = llm(REIMBURSE_PROMPT, {"deposits": items}, {
            "id": {"type": "integer"},
            "reimburses": {"type": "integer"},
            "work_expense": {"type": "boolean"},
            "confidence": CONFIDENCE,
        })
        for p in batch:
            a = answers.get(p["id"])
            if not a or a["confidence"] == "low":
                continue
            cat = allowed[p["id"]].get(a["reimburses"])
            if not cat:
                continue
            if a["work_expense"]:
                cat = INCOME
            p.update(
                category=cat,
                reimburses=[{
                    "expense": a["reimburses"],
                    "amount": p["amount"],
                    "category": cat,
                }],
                source="reimbursement",
                confidence=a["confidence"],
            )
        print(
            f"reimbursements: {i + len(batch)}/{len(single)}",
            file=sys.stderr,
        )


def propose():
    categories = sorted(
        c["attributes"]["name"] for c in paged("/api/v1/categories")
    )
    pending = []
    for group in search(f"has_no_category:true -tag_is:{REVIEW_TAG}"):
        for j in group["attributes"]["transactions"]:
            # Own-account transfers are not spending: no category.
            if not j["category_name"] and j["type"] != "transfer":
                pending.append((group["id"], j))

    proposals, to_llm, cache = [], [], {}
    for gid, j in pending:
        cat = history(j, cache)
        if cat:
            proposals.append(proposal(gid, j, cat, "history", "high"))
        else:
            to_llm.append((gid, j))

    shots = examples() if to_llm else []
    for i in range(0, len(to_llm), BATCH):
        batch = to_llm[i:i + BATCH]
        answers = categorize([j for _, j in batch], categories, shots)
        for gid, j in batch:
            a = answers.get(int(j["transaction_journal_id"]))
            cat = a["category"] if a else UNSURE
            conf = a["confidence"] if a else "low"
            if cat == UNSURE or conf == "low":
                cat = None
            proposals.append(proposal(gid, j, cat, "llm", conf))
        print(f"llm: {i + len(batch)}/{len(to_llm)}", file=sys.stderr)
    reimbursements(proposals)
    return proposals


def proposal(gid, j, category, source, confidence):
    return describe(j) | {
        "group_id": gid,
        "tags": j["tags"],
        "category": category,
        "source": source,
        "confidence": confidence,
    }


def apply(proposals):
    """A null category without reimburses tags it for review instead."""
    by_group = {}
    for p in proposals:
        by_group.setdefault(p["group_id"], []).append(p)
    link_type = next(
        t["id"] for t in paged("/api/v1/link-types")
        if t["attributes"]["name"] == "Reimbursement"
    )
    totals = [0, 0, 0]
    with ThreadPoolExecutor(WORKERS) as pool:
        results = pool.map(
            lambda item: apply_group(*item, link_type), by_group.items()
        )
        for n, counts in enumerate(results, 1):
            totals = [a + b for a, b in zip(totals, counts)]
            if n % 100 == 0:
                print(f"applied: {n}/{len(by_group)}", file=sys.stderr)
    done, review, linked = totals
    aligned = align(link_type)
    print(
        f"categorized {done}, tagged {REVIEW_TAG} {review}, "
        f"linked {linked} reimbursements, aligned {aligned}",
        file=sys.stderr,
    )


def apply_group(gid, props, link_type):
    """Returns (categorized, tagged for review, linked)."""
    group = firefly("GET", f"/api/v1/transactions/{gid}")["data"]
    journals = group["attributes"]["transactions"]
    changes = {p["id"]: p for p in props}
    # Expenses of several categories split the deposit, one split each.
    for j in journals:
        p = changes.get(int(j["transaction_journal_id"]))
        if p and not j["category_name"] and len(journals) == 1:
            cats = {r["category"] for r in p.get("reimburses") or []}
            if len(cats) > 1:
                return split_deposit(gid, j, p, link_type)
    splits = []
    done = review = linked = 0
    for j in journals:
        jid = int(j["transaction_journal_id"])
        split = {"transaction_journal_id": jid}
        p = changes.get(jid)
        if p and not j["category_name"]:
            tags = [t for t in j["tags"] if t != REVIEW_TAG]
            if p["category"]:
                split["category_name"] = p["category"]
                tags.append(AUTO_TAG)
                done += 1
            else:
                tags.append(REVIEW_TAG)
                review += 1
            split["tags"] = tags
        splits.append(split)
    # Every split is listed: an update that omits one deletes it.
    put_group(gid, splits)
    for p in props:
        if not p["category"]:
            continue
        for r in p.get("reimburses") or []:
            linked += link(link_type, r["expense"], p["id"])
            if r["category"] == INCOME:
                to_income(r["expense"])
    return done, review, linked


def put_group(gid, splits, title=None):
    body = {
        "apply_rules": False,
        "fire_webhooks": False,
        "transactions": splits,
    }
    if title:
        body["group_title"] = title
    return firefly("PUT", f"/api/v1/transactions/{gid}", body)["data"]


def split_deposit(gid, j, p, link_type):
    """One split per reimbursed expense, each with that expense's category."""
    tags = [t for t in j["tags"] if t != REVIEW_TAG] + [AUTO_TAG]
    splits = []
    for i, r in enumerate(p["reimburses"]):
        split = {
            "order": i,
            "amount": r["amount"],
            "category_name": r["category"],
            "tags": tags,
        }
        if i == 0:
            split["transaction_journal_id"] = int(j["transaction_journal_id"])
        else:
            split |= {
                "type": "deposit",
                "date": j["date"],
                "description": j["description"],
                "source_id": j["source_id"],
                "destination_id": j["destination_id"],
            }
        splits.append(split)
    group = put_group(gid, splits, title=j["description"])
    by_order = {
        t["order"]: int(t["transaction_journal_id"])
        for t in group["attributes"]["transactions"]
    }
    linked = sum(
        link(link_type, r["expense"], by_order[i])
        for i, r in enumerate(p["reimburses"])
    )
    return len(splits), 0, linked


def journal(jid):
    """(group id, the journal, all journals of its group)."""
    group = firefly("GET", f"/api/v1/transaction-journals/{jid}")["data"]
    journals = group["attributes"]["transactions"]
    j = next(t for t in journals if int(t["transaction_journal_id"]) == jid)
    return group["id"], j, journals


def set_category(jid, category):
    gid, _, journals = journal(jid)
    put_group(gid, [
        {"transaction_journal_id": int(t["transaction_journal_id"])}
        | ({"category_name": category}
           if int(t["transaction_journal_id"]) == jid else {})
        for t in journals
    ])


def to_income(expense):
    """A repaid work expense is Income, unless a human categorized it."""
    _, j, _ = journal(expense)
    if j["category_name"] != INCOME and (
        not j["category_name"] or AUTO_TAG in j["tags"]
    ):
        set_category(expense, INCOME)


def align(link_type):
    """Give each auto-categorized reimbursement its expense's category.

    Runs every time, so a category fixed by hand on an expense reaches
    the deposits that pay it back.
    """
    fixed = 0
    for lk in paged("/api/v1/transaction-links"):
        a = lk["attributes"]
        if str(a["link_type_id"]) != str(link_type):
            continue
        _, expense, _ = journal(int(a["inward_id"]))
        deposit_id = int(a["outward_id"])
        _, deposit, _ = journal(deposit_id)
        want = expense["category_name"]
        if (want and deposit["category_name"] != want
                and AUTO_TAG in deposit["tags"]):
            set_category(deposit_id, want)
            fixed += 1
    return fixed


def link(link_type, expense, deposit):
    """Firefly's inward side is the one that "is reimbursed by"."""
    path = f"/api/v1/transaction-journals/{deposit}/links"
    for existing in paged(path):
        if int(existing["attributes"]["inward_id"]) == expense:
            return 0
    firefly("POST", "/api/v1/transaction-links", {
        "link_type_id": link_type,
        "inward_id": expense,
        "outward_id": deposit,
    })
    return 1


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument(
        "--dry-run", action="store_true",
        help="print proposals as JSON lines; change nothing",
    )
    mode.add_argument(
        "--apply", metavar="FILE",
        help="apply proposals from FILE ('-' for stdin) without the LLM",
    )
    mode.add_argument(
        "--review", action="store_true",
        help="print the needs-review queue as CSV with guessed categories",
    )
    mode.add_argument(
        "--review-apply", metavar="FILE",
        help="set the categories filled in a --review CSV ('-' for stdin)",
    )
    args = ap.parse_args()

    if args.review:
        review_export(sys.stdout)
        return
    if args.review_apply:
        src = (sys.stdin if args.review_apply == "-"
               else open(args.review_apply, newline=""))
        review_import(src)
        return

    if args.apply:
        src = sys.stdin if args.apply == "-" else open(args.apply)
        apply([json.loads(line) for line in src if line.strip()])
        return
    proposals = propose()
    if args.dry_run:
        for p in proposals:
            print(json.dumps(p, ensure_ascii=False))
    else:
        apply(proposals)


if __name__ == "__main__":
    main()
