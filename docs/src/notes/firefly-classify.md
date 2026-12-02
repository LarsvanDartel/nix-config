# firefly-classify

Source: `modules/den/aspects/services/_firefly-classify.py`, wired up in `services/firefly.nix`.

## Flow

`firefly-classify.service` runs after every `firefly-auto-import.service` (it is `wantedBy` that unit). It only looks at transactions with no category and without the `needs-review` tag:

1. **Firefly rules** come first, during the import: the importer's `config.json` has `"rules": true`. Rules are optional; there are none yet.
2. **Counterparty history**: when three or more earlier transactions with the same expense/revenue account all have the same category, that category is reused. Transfers are skipped, since both sides are own accounts. Accounts are keyed by the bank's counterparty name; see [Counterparties](#counterparties).
3. **LLM**: the rest goes to OpenRouter (`cosmos.services.firefly.classifyModel`, Claude Haiku by default) in batches of 40. Routing allows only zero-data-retention endpoints, and structured output limits each answer to one of the existing Firefly categories or `UNSURE`. Every request carries up to 80 already-categorized transactions as examples, one per counterparty, preferring categories set by hand. The prompt's guidance names the categories by hand: a new category is offered to the model immediately, but it only gets a description when you add one to `PROMPT`.
4. **Reimbursements**: a deposit that is still Other Income or unsure is shown to the LLM along with up to 25 categorized withdrawals from the 60 days before it (to 3 days after) that are at least its amount. If the model picks one with medium or high confidence, the deposit gets that expense's category, so a friend's Tikkie for dinner offsets Food & Drinks instead of counting as income. It is also linked to the expense with Firefly's `Reimbursement` link type ("is (partially) reimbursed by").

The tool tags everything it sets `auto-categorized`. It tags `UNSURE` or low-confidence answers `needs-review` and leaves their category empty; later runs skip those until a human acts.

## Reviewing

- `tag_is:needs-review` in Firefly's search lists what is waiting for a human. Set the category and remove the tag.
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

All 1409 transactions from 2019-01 to 2026-12 were classified on 2026-12-02 by a dry run, a human pass over the ambiguous counterparties, and `--apply`. A `pg_dump -Fc` from just before the apply is at `/var/lib/firefly-iii/pre-classify-2026-12-02.dump` on endeavour; delete it once the categories have been checked.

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

## Token

It uses the importer's Firefly personal access token (`keys/firefly/importer-access-token`). Firefly tokens are not scoped, so a separate one would only make revoking finer-grained.
