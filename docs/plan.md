# Prescription Explorer: project plan

> **A record, not the current plan.** This is the developer's plan as the agent first read it, on 21 November 2026 at 22:03 UTC, in answer to [the first prompt](../README.md#commit-zero-the-first-prompt). It is word for word, with two kinds of exception: the byline gives the developer's public name, and three passages of business context are marked "[withheld: business context]". The decisions that followed changed it, starting with the load window and a report builder; [spec.md](spec.md) is what was built.

Nov 21, 2026 · Marcelo Katogui

## Goal and scope

A public R Shiny app that answers lookups on NHS England prescribing data in under 300 ms at 51 million rows, built as an R package with a coverage gate in CI. [Withheld: business context.]

**In scope for v1**

- Drug lookup: search by name or BNF code, then monthly items, quantity and cost
- Practice lookup: search by name or code, then top drugs and monthly totals
- Regional comparison for one drug across regions
- CSV export of the current view

**Out of scope for v1**

- Econometric models (generic entry, price and volume decomposition). These are v2, on top of the same schema
- Login, user accounts, any write path

**Targets**

| Measure | Target |
| --- | --- |
| Lookup latency, p95, warm database | Under 300 ms |
| Each app query in psql | Under 50 ms, no sequential scan on the fact table |
| Test coverage | 85% or more, enforced in CI |
| Rows loaded | About 51 million (three months) |

## Dataset

The source is the [English Prescribing Dataset (EPD) with SNOMED Code](https://opendata.nhsbsa.net/dataset/english-prescribing-dataset-epd-with-snomed-code) from NHSBSA. The older EPD without SNOMED codes was retired after the June 2025 data, so the loader targets the SNOMED version only.

| Fact | Value |
| --- | --- |
| Content | Prescriptions issued by NHS primary care prescribers in England and dispensed in the community |
| Size | About 17 million rows added per month |
| Months available | November 2020 to September 2026, one file per month |
| Publication | Around the 20th of each month, two months after the data month |
| Access | CSV or ZIP per month, plus a Data API per monthly resource |
| Licence | Open Government Licence 3.0, with the attribution "NHSBSA Copyright 2021-2026" |
| Coding | BNF, dm+d and SNOMED CT |

**Load window.** Start with the three most recent months (July to September 2026), about 51 million rows. Twelve months, about 200 million rows, is a later scale test and needs no schema change.

**To confirm in phase 0.** The dataset page does not list columns or the exact row grain. Read the release guidance document and one file header before writing the schema. Expected, not yet verified: one row per practice, presentation and month, with items, quantity, net ingredient cost and actual cost as measures.

## Data model

One fact table partitioned by month, two dimensions, two rollups, and a schema of thin views that is the only thing the app can read. Monthly partitioning is justified here because every query filters on month and each load adds exactly one partition.

| Object | Kind | Holds | Indexes |
| --- | --- | --- | --- |
| `raw.epd_staging` | Unlogged table | One monthly CSV, loaded with `COPY` | None |
| `core.prescribing` | Fact, range partitioned by `year_month` | Month, practice key, presentation key, measures | `(presentation_id, year_month)` with measures in `INCLUDE`; `(practice_id, year_month)` |
| `core.dim_presentation` | Dimension | BNF code, description, chemical substance, BNF hierarchy, SNOMED code | Unique on BNF code; trigram GIN on description |
| `core.dim_practice` | Dimension | Practice code, name, postcode, ICB, region | Unique on code; trigram GIN on name |
| `core.agg_chemical_month` | Rollup table | Chemical, month, region totals | `(chemical_id, year_month)` |
| `core.agg_practice_month` | Rollup table | Practice, month totals | `(practice_id, year_month)` |
| `app.v_*` | Plain views | Joins of fact or rollup to dimensions, no aggregation | Use the base indexes |

**Rules**

- Integer surrogate keys in the fact table. The 15 character BNF code lives only in the dimension
- Rollups are tables, not materialized views, so each load updates one month instead of recomputing everything
- The app role has `SELECT` on schema `app` only, plus a 5 second `statement_timeout`

**Monthly load, one idempotent command per month**

1. Download the month and validate the header against the expected columns
2. `COPY` into staging
3. Upsert new presentations and practices into the dimensions
4. Create the month partition, insert, build its indexes
5. Rebuild that month in both rollups
6. `ANALYZE`, then compare the row count with the source file

## Application

An R package where modules hold no SQL and every query lives in one file of `fetch_*()` functions that read the `app` views.

| File | Role |
| --- | --- |
| `R/fct_queries.R` | All SQL. Each function takes the pool and plain arguments, returns a tibble |
| `R/mod_search.R` | Server side selectize over presentations and practices, backed by the trigram indexes |
| `R/mod_drug.R` | Monthly series chart and table for one drug |
| `R/mod_practice.R` | Top drugs and monthly totals for one practice |
| `R/mod_region.R` | One drug compared across regions, from the rollup |
| `R/utils_validate.R` | Pure input parsing and validation |
| `data-raw/load_month.R` | The monthly loader |

**Performance rules**

- One `pool` per process with `RPostgres`
- Inputs debounced at 300 ms
- Results cached with `bindCache()` keyed on the query parameters, shared across sessions
- Any query that can exceed 100 ms runs in `ExtendedTask` so it does not block other users
- Tables are server side, with keyset paging in SQL
- Modules receive their fetch function as an argument, so they can be tested without a database

**Deployment.** Docker image for the app and a Postgres instance on the same host, deployed through Coolify like the existing sites. The monthly loader runs as a scheduled job after the 20th.

## Testing and coverage

Every pull request runs the unit tests and measures coverage in the same command, and cannot merge below 85%.

| Layer | Tool | Runs against | Proves |
| --- | --- | --- | --- |
| Pure functions | `testthat` | Nothing external | Validation, parsing, formatting |
| Queries | `testthat` | Postgres service container seeded with about 5,000 fixture rows sampled from a real file | The SQL returns correct rows. SQL is never mocked |
| Modules | `shiny::testServer()` | A fake fetch function | Reactive logic, debounce, empty and error states |
| Loader | `testthat` | A 1,000 row sample CSV | Idempotence, header validation, row count check |
| End to end | `shinytest2`, three to five flows | The running app on the fixture database | The wiring works in a browser |
| Query plans | `EXPLAIN (ANALYZE, FORMAT JSON)` | The full 51 million row database, nightly | No sequential scan on the fact table, each query under 50 ms |

**CI gate**

```r
cov <- covr::package_coverage(type = "tests")
covr::report(cov, file = "coverage.html")
stopifnot(covr::percent_coverage(cov) >= 85)
```

**Rules**

- Coverage comes from the unit, query, module and loader tests. `shinytest2` runs the app in a separate process and is not counted by default
- Each `fetch_*()` function ships with two tests: one for correctness on the fixture, one plan assertion on the full database
- The gate is set up in phase 0 on an empty package, before any feature code exists

## Phases

Seven phases, about 15 working days in total. The day counts are estimates, not commitments. At 10 hours a week that is roughly 12 weeks.

| Phase | Deliverable | Exit criterion | Days |
| --- | --- | --- | --- |
| 0. Setup | Repo, package skeleton, Docker Compose with Postgres, CI with the coverage gate, columns and grain confirmed | CI is green, and fails when a test is deleted | 1 |
| 1. Data | Schema, loader, one month loaded | One command loads a month and the row count matches the source file | 3 |
| 2. Scale | Three months loaded, indexes, rollups, views, plan checks | Every app query under 50 ms in psql at 51 million rows, no sequential scan | 2 |
| 3. Data layer | `fetch_*()` functions with tests | Every fetch function has a correctness test and a plan assertion | 2 |
| 4. App | Search, drug, practice and region modules | p95 lookup under 300 ms, `testServer` tests for each module, coverage at 85% | 4 |
| 5. Ship | `shinytest2` flows, deployment, scheduled monthly load | Public URL is up, and a new month loads unattended | 2 |
| 6. Write up | README, architecture post, benchmark numbers | Published and linked from the company site | 1 |

**Order matters.** Phases 1 and 2 come before any Shiny code, because the speed target is won or lost in the database. If phase 2 misses its exit criterion, fix the schema before building modules on it.

## Risks and open decisions

The main risk is not technical: this is 15 days that compete with [withheld: business context].

| Risk | Mitigation |
| --- | --- |
| The project displaces the three standing priorities | Treat it as [withheld: business context], and stop after phase 2 if it is not serving that |
| Server disk and memory for 51 million rows plus indexes are unknown | Measure table and index size after one month in phase 1, then multiply before loading three |
| Columns and row grain are unverified | Confirmed in phase 0 from the release guidance and a file header |
| The publisher changes the file format again, as it did in 2025 | The loader validates the header and fails loudly instead of loading shifted columns |
| Licence attribution is missed | Attribution line in the app footer and README from phase 0 |

**Open decisions**

- [ ] Load window: three months (51 million rows) or twelve (about 200 million)
- [ ] Public demo or link shared only with prospects
- [ ] Repository public or private
- [ ] Charting library, one only
- [ ] Which econometric module leads v2
