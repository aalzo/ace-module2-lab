# Contracts

Contracts are the source of truth for the L2 contract checks that the evaluation team runs. Change a contract in the
same work item as the code that implements it.

## Contract files

- [`swagger.yml`](../../swagger.yml)

## Endpoints under contract

- `routes/login.ts`
- `.github/scripts/cm_triage.py`
- `.github/scripts/extract_cm_diff.py`

## Contract invariants

- routes/login.ts uses parameterized Sequelize replacements with zero raw SQL string interpolation
- .github/scripts/cm_triage.py parses cm JSON reports and exports deterministic high_critical and fix_ids counts
- Branch main (528d8223becbb5dd8ac5d0ecea56d3aa93538728) and PR #1 remain strictly untouched
