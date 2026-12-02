# firefly-classify — fills in missing Firefly III categories via an LLM.
import argparse
import datetime
import json
import os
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
# Reimbursements: deposits per request, and how far back an expense may be.
DEPOSIT_BATCH = 10
WINDOW_DAYS = 60
CANDIDATES = 25
# A categorizing PUT takes ~3 s server-side, mostly waiting; php-fpm has 32.
WORKERS = 8

PROMPT = """\
You assign a category to each personal bank transaction of one person \
living in the Netherlands (Rabobank). Descriptions are often Dutch.

Pick exactly one category per transaction from the allowed list. \
Guidance, where the names are ambiguous:
- Groceries: supermarkets and grocery stores (Albert Heijn, Jumbo, Lidl).
- Food & Drinks: restaurants, cafes, bars, takeaway, canteens, \
delivery apps.
- Hosting: servers, VPS, domains, cloud storage, other infrastructure.
- Subscriptions: recurring consumer services (streaming, software, \
phone plan) that are not hosting.
- Savings: transfers between the person's own accounts.
- Interest: interest paid by the bank.
- Other Income: incoming money that is not salary or interest, \
such as refunds and repayments by friends.
- Online Shopping: web shops for goods (bol.com, Amazon, AliExpress).
- Travel & Vacation: flights, hotels, and spending abroad on holiday.
- Sport: gyms, climbing, swimming pools, sports clubs (except sailing, \
which has its own category).
- Personal Care: hairdressers, drugstores.
- Household: home goods, garden, pets.
- Entertainment: cinema, concerts, events, venues.
- Other: identifiable, but fits nothing else.

rabobank_code is the bank's transaction type: ba/bc card payment \
(bc contactless), ei/eb direct debit, id iDEAL web payment, \
ga cash withdrawal, sb salary, tb own-account transfer, \
bg/cb outgoing/incoming transfer.

from/to are the account names Firefly stored. It keys accounts on IBAN \
and keeps the first name seen, so a payment provider's IBAN (Adyen, \
Stripe, Mollie, Buckaroo, CM.com, PayPal) can carry an unrelated \
merchant's name: Google Play or Wikimedia payments may show up as \
"Booking.com". When the description names a merchant, trust it over \
the account name.

Answer UNSURE rather than guess when the counterparty and description \
do not make the category clear, e.g. a payment request (Tikkie, \
betaalverzoek) from a person without a telling description. \
confidence is high when the counterparty alone settles it, medium when \
it is a reasonable reading, low otherwise.
"""

REIMBURSE_PROMPT = """\
Each deposit below may pay back part or all of one earlier expense of \
one person living in the Netherlands: a friend or relative settling a \
share through a payment request (Tikkie, betaalverzoek) or a transfer. \
Descriptions are often Dutch.

For each deposit, pick the candidate expense it reimburses from its own \
candidate list, judging by what the descriptions name, the date \
(usually days to a few weeks after the expense) and the amount (often \
the expense split between several people). Answer 0 when no candidate \
clearly fits. Salary, government payments (Belastingdienst, DUO), \
interest, shop refunds and gifts are not reimbursements.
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

    Needs two or more agreeing transactions: one could be a one-off.
    Transfers have an own account on both sides, so no counterparty.
    """
    if journal["type"] == "transfer":
        return None
    cp_id = counterparty(journal)[0]
    if cp_id not in cache:
        cats = []
        path = f"/api/v1/accounts/{cp_id}/transactions"
        for group in paged(path):
            for j in group["attributes"]["transactions"]:
                if j["category_name"]:
                    cats.append(j["category_name"])
        unanimous = len(cats) >= 2 and len(set(cats)) == 1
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


def categorize(batch, categories, shots):
    user = {
        "categories": categories,
        "examples_already_categorized": shots,
        "transactions": [describe(j) for j in batch],
    }
    return llm(PROMPT, user, {
        "id": {"type": "integer"},
        "category": {"enum": categories + [UNSURE]},
        "confidence": CONFIDENCE,
    })


def day(s):
    return datetime.date.fromisoformat(s[:10])


def reimbursements(proposals):
    """Give a deposit that pays back an expense that expense's category.

    Only deposits the other steps left as Other Income or unsure.
    """
    deposits = [
        p for p in proposals
        if p["type"] == "deposit" and p["category"] in (None, "Other Income")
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
            if cat:
                expenses.append(describe(j) | {"category": cat})

    for i in range(0, len(deposits), DEPOSIT_BATCH):
        batch = deposits[i:i + DEPOSIT_BATCH]
        items, allowed = [], {}
        for p in batch:
            d = day(p["date"])
            cands = sorted(
                (
                    e for e in expenses
                    if d - window <= day(e["date"]) <= d + ahead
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
            "confidence": CONFIDENCE,
        })
        for p in batch:
            a = answers.get(p["id"])
            if not a or a["confidence"] == "low":
                continue
            cat = allowed[p["id"]].get(a["reimburses"])
            if cat:
                p.update(
                    category=cat,
                    reimburses=a["reimburses"],
                    source="reimbursement",
                    confidence=a["confidence"],
                )
        print(
            f"reimbursements: {i + len(batch)}/{len(deposits)}",
            file=sys.stderr,
        )


def propose():
    categories = sorted(
        c["attributes"]["name"] for c in paged("/api/v1/categories")
    )
    pending = []
    for group in search(f"has_no_category:true -tag_is:{REVIEW_TAG}"):
        for j in group["attributes"]["transactions"]:
            if not j["category_name"]:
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
    """A null category tags the transaction for review instead."""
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
    print(
        f"categorized {done}, tagged {REVIEW_TAG} {review}, "
        f"linked {linked} reimbursements",
        file=sys.stderr,
    )


def apply_group(gid, props, link_type):
    """Returns (categorized, tagged for review, linked)."""
    group = firefly("GET", f"/api/v1/transactions/{gid}")["data"]
    changes = {p["id"]: p for p in props}
    splits = []
    done = review = linked = 0
    for j in group["attributes"]["transactions"]:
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
    firefly("PUT", f"/api/v1/transactions/{gid}", {
        "apply_rules": False,
        "fire_webhooks": False,
        "transactions": splits,
    })
    for p in props:
        if p.get("reimburses") and p["category"]:
            linked += link(link_type, p["reimburses"], p["id"])
    return done, review, linked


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
    args = ap.parse_args()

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
