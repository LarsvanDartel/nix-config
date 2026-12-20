# firefly-classify

Source: `modules/den/aspects/services/_firefly-classify.py`, wired up in `k8s/firefly.nix`.

## Flow

`firefly-classify.service` runs after every `firefly-auto-import.service` (it is `wantedBy` that unit). It only looks at transactions with no category and without the `needs-review` tag. Own-account transfers never get a category: Firefly already leaves them out of spending.

1. **Firefly rules** come first, during the import: the importer's `config.json` has `"rules": true`. Rules are optional; there are none yet.
2. **Counterparty history** (withdrawals only): when three or more earlier transactions with the same expense account all have the same category, that category is reused. A person sending you money is no hint, since one month it is allowance and the next a repayment. Accounts are keyed by the bank's counterparty name; see [Counterparties](#counterparties).
3. **LLM**: the rest goes to OpenRouter (`classifyModel` in `k8s/firefly.nix`, Claude Haiku by default) in batches of 40. Routing allows only zero-data-retention endpoints, and structured output limits each answer to one of the existing Firefly categories or `UNSURE`. Every request carries up to 80 already-categorized transactions as examples, one per counterparty, preferring categories set by hand. `PROMPT` describes each category, so renaming or adding one means editing it.
4. **Reimbursements**: every pending deposit except salary is matched against withdrawals.
   - A Rabobank payment request for several transactions ("2 transacties") is matched by exact sum: the set of that many withdrawals from the 60 days before it that add up to the cent. When several sets fit, the one whose oldest expense is newest wins; a tie there matches nothing.
   - Any other deposit is shown to the LLM along with up to 40 categorized withdrawals from the 120 days before it (to 3 days after) that are at least its amount. The LLM picks at most one.
   - A matched deposit gets its expense's category. If several expenses have different categories, it is split into one part per expense. Each part is linked to its expense with Firefly's `Reimbursement` link type ("is (partially) reimbursed by").
   - A club or employer repaying costs made while coaching or working (`work_expense`) makes both the deposit and the expense Income, unless a human categorized the expense.
5. **Alignment**: every run then gives each auto-categorized reimbursement its linked expense's current category, so a category fixed by hand on an expense carries over to the repayments.

The tool tags everything it sets `auto-categorized`. It tags `UNSURE` or low-confidence answers `needs-review` and leaves their category empty; later runs skip those until a human acts.

## Categories

Groceries, Food & Drinks, Transport, Shopping, Leisure (including sport, sailing and travel), Bills (subscriptions, hosting, healthcare, taxes), Education, Salary, Income (everything else earned or received) and Other (including donations). On 2026-12-02 they replaced 23 finer categories. Money that pays back something you bought takes that purchase's category, not Income.

## Reviewing

- `tag_is:needs-review` in Firefly's search lists what is waiting for a human. Set the category and remove the tag. To do the whole queue at once, from voyager:

  ```bash
  ssh endeavour sudo firefly-classify --review > review.csv        # category column holds the model's best guess
  ssh endeavour sudo firefly-classify --review-apply - < review.csv # sets every row whose category is filled in
  ```

  Fix the wrong guesses and clear the category of a row to leave it queued. Rows are sorted by counterparty, so repeats are next to each other. An unknown category name aborts the run before anything is written.
- `tag_is:auto-categorized` lists what the tool decided. When you correct one, also remove the tag: the example set prefers transactions without it, so the correction teaches later runs.

## Running by hand

On endeavour, as root (the wrapper reads the sops files when it has no systemd credentials):

```bash
sudo firefly-classify --dry-run > proposals.jsonl   # one JSON line per transaction, nothing written
sudo firefly-classify --apply proposals.jsonl       # writes them; a null category means needs-review
sudo systemctl start firefly-classify               # classify and apply in one go
```

Edit `category` in the dry-run file before `--apply` to override the model, or set `reimburses` to `null` to drop a match. `--apply` skips a transaction that has gained a category in the meantime.

## Back-fill

All 1409 transactions from 2019-01 to 2026-12 were classified on 2026-12-02 by a dry run, a human pass over the ambiguous counterparties, and `--apply`.

Large applies are slow because of Firefly, not the tool. Every category change makes Firefly rewrite `balance_before`/`balance_after` for each transaction of the asset account, one autocommitted `UPDATE` per row, so the time goes to WAL fsyncs (about 3 s per transaction here). Parallel requests alone hardly help. For a bulk apply, turn off synchronous commit for Firefly's role, which made it about 17× faster, and turn it back on afterwards:

```bash
sudo -u postgres psql -d firefly-iii -c 'ALTER ROLE "firefly-iii" SET synchronous_commit = off'
sudo firefly-classify --apply proposals.jsonl
sudo -u postgres psql -d firefly-iii -c 'ALTER ROLE "firefly-iii" RESET synchronous_commit'
```

If the host crashes while this is off, the last moments of commits can be lost, but the database is not corrupted. The nightly run only writes a handful of transactions, so it leaves the setting alone.

## Counterparties

Firefly resolves a counterparty account by ID, then IBAN, then name. It also stores the IBAN on every account it creates. Payment providers (Adyen, Mollie, Tikkie, ING/Rabo Betaalverzoek, MultiSafepay, GlobalCollect) collect for many merchants through one IBAN, so each provider IBAN stuck to whichever account saw it first. For example, a Stichting Popcluster ticket, Google, Pathé and Temu all became "Booking.com", and Steam became "Google Play Store".

`_firefly-importer-counterparty-by-name.patch` stops the importer from sending a counterparty's IBAN unless it is one of your own accounts. It still uses the IBAN itself to detect transfers. Firefly then keys expense and revenue accounts on the bank's counterparty name, so those accounts no longer carry an IBAN.

On 2026-12-02, 248 historical transactions were moved to their bank name. The names came from the importer's stored jobs (`storage/import-jobs/*.json`, `converted_transactions[].transactions[]`, matched on `external_id`), and the 185 automatic categories among them were cleared and redone. The PSD2 feed truncates the bank's remittance text, so a word visible in the Rabobank app can be missing from Firefly altogether.

## Importer upgrades

Importer 2.3.6 to 2.3.11 store an incoming transfer between own accounts the wrong way round: savings to checking becomes checking to savings (upstream #13387). `_firefly-importer-eb-transfer-direction.patch` backports the 2.3.12 fix until nixpkgs ships it.

The 2026-12-10 upgrade to 2.3.10 changed Enable Banking's `external_id` from the bank's entry reference (`1373`) to `<account hash>-<entry reference>`. Identifier-based duplicate detection then missed the 30-day re-fetch window, so on 2026-12-11 every transaction from 2026-11-11 to 2026-12-10 was imported a second time. After an importer upgrade whose changelog warns about duplicates, compare Firefly's checking balance with the bank's once the first run is done.

## Token

It uses the importer's Firefly personal access token (`firefly/importer-access-token`). Firefly tokens are not scoped, so a separate one would only make revoking finer-grained.
