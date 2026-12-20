# prexp (development version)

- **A page left open follows a month loaded** (#155): a session read the data's window once, so a page opened before a load still offered the month the load dropped, and showed it as a month without prescribing, at 0. A session now reads the window again every minute, and its views change only when a month is loaded; a range that starts or ends in a month that has left the window is moved into it. From a review of the whole repository, with these smaller fixes:
  - A link that gives a view's Measure buttons two values no longer stops them: they are drawn as the Report tab's format buttons are.
  - A slide's title is smaller when it would not fit its box in two lines, so that a long label does not spill over the summary under it.
  - `fetch_task()` is removed: no view's fetch takes 100 ms, and the exports are what the background workers run. The three views share the wiring of their months and measure controls, and one function escapes text for HTML and XML.
  - A test shows that a round count, such as 100,000 rows, reaches an `int8` parameter whole.

- **The search tells chemical substances of the same name apart** (#153): the BNF gives a drug one chemical substance code for each of its uses, so the search listed "Beclometasone dipropionate" three times, with a code under each. A chemical substance whose name another one shares now shows its BNF chapter after its code: Respiratory System, Ear, Nose and Oropharynx, or Skin. In the twelve months to September 2026, 122 names are shared by 301 codes. For 34 of them two of the codes are in one chapter, and still differ by their codes alone. `fetch_search_drugs()` returns two more columns, `bnf_chapter_name` and `name_shared`.

- **A load says when a January's list of code changes is missing** (#151): the join of #148 needs NHSBSA's list of the codes that changed with each January's data, which someone adds to the package each year. Nothing checked that it was there. Now, once January's month is loaded after other months without its list, the join says so each time it runs, and the monthly load ends with an error after loading a month, so its alert fires when January's month arrives and with each month after it. A run with nothing to load does not fail.

- **A drug whose BNF code changed is one series** (#148): NHSBSA changes some presentation codes each January, and the dataset keeps the old code in the months before, so a drug showed as one series that ended in December and another that began in January. The loader now moves the earlier months to the new code after each load, with NHSBSA's list of the changes, which the package ships. Beclometasone dipropionate no longer appears to fall by 73% in January 2026, when its formoterol inhalers moved to a chemical substance of their own. Every month's totals are unchanged. A report's link that names an old code opens the new one. `join_code_changes()` runs the join on its own. An old code that became two new ones is not joined, and practices that close or merge are still not linked.

- **Codes that change, practices that merge** (#147): the About tab and the exports now tell the reader that a drug's series follows its BNF code, which NHSBSA changes for some presentations each January, and that a practice that closes or merges is not linked to another. In January 2026 the beclometasone with formoterol inhalers moved to a chemical substance of their own, so beclometasone dipropionate shows a fall that month that is the change of code. The spec states the rule (§3.2), and `docs/dataset.md` has what was measured against NHSBSA's list of the changes.

- **The plan the first prompt read** (#145): `docs/plan.md` is the developer's plan as the agent first read it on 21 November, word for word but for the byline and three passages of business context, which are marked as withheld. The README links to it under the first prompt, in the method and in its list of documents.
- **The README shows the first prompt** (#143): "don't write any code, just start reading the md in this folder", sent 34 hours before the first commit. With it: why it works, what the developer and the agent did before any code, and how to start a project the same way.
- **A simple header** (#141): one row with the KATONOMETRICA wordmark, which links to katonometrica.com, the app's name, the five tabs and the theme button, after a skip link to the content. On a narrow screen the tabs go under the name, and no menu button hides them. It replaces the two rows of #137, which put katonometrica.com's own bar, with its sections and Book a call, over the tabs. The README's screenshots show it.
- **KATONOMETRICA's look** (#129, the app's part): the app looks like katonometrica.com. Dark by default, with a light theme and a button that switches it and is remembered; IBM Plex Sans and Mono, served with the app; the brand's navy and gold, square corners and flat surfaces. The charts take the theme's colours without being drawn again. Where the site's colours fall short of WCAG AA, the app uses stronger ones.
- **The exports in KATONOMETRICA's look** (#129, the exports' part): the PowerPoint, Word and Excel files take the brand's light colours, the app's chart colours among them, and IBM Plex Sans. An Office file cannot carry the font, so their themes name it with IBM's classification of it: Microsoft 365 downloads IBM Plex as a cloud font, and Office without cloud fonts, or LibreOffice, draws a sans of its own chosen by that classification. Slides and tables are measured in both Plex and Arial, so that they fit either. The templates' colour schemes are the brand's, for anything a reader adds, and the cover and the title page carry the KATONOMETRICA wordmark, linked to katonometrica.com.
- **One message for each lookup** (#125): a view's results are drawn again only when their layout changes, and each chart once, at the width the browser reports. The shared cache keeps drawn charts as well as fetches.
- **Deploys from CI** (#118): a merge to `main` that publishes a new app image deploys the app and the jobs container to production.
- **The server's measurements** (#124), in `docs/benchmarks.md`, and again after #125: lookups at 141 ms at the median and 540 ms at the 95th percentile (569 ms before), and 699 ms for the largest chemical (957 ms before). The load test's sessions are recorded again by `bench/drive.R`.
- **The README and the architecture page:** how the project was built, specification first; a diagram that can be read at the page's width; the techniques table brought up to date. The screenshots, the badges and the diagram in KATONOMETRICA's look (#129).
- **The README leads with the method** (#135): the developer's plan, then the specification and the issues with their checks, written from it by the agent and approved before any code; a pull request for each change, naming its issue; CI; and the stop at each phase's end. Then how it went, and one requirement traced end to end. `docs/case-study.md` gives the evidence: the specification's and the issues' changes, drift against the targets, what the reviews and the developer caught, estimates against elapsed time, and where the agent failed. The full techniques table moves to `docs/architecture.md`.

# prexp 0.1.0

The first release: Prescription Explorer in production, over a rolling twelve months of the English Prescribing Dataset (EPD) with SNOMED codes.

## The app

- **Three views,** each with a search box: a drug (a chemical substance or one of its presentations), a practice, and a drug compared across England's regions. Each has a chart, a table and a CSV download, in items, ADQ usage, net ingredient cost or actual cost.
- **A report:** pin views with notes, export them to PowerPoint, Word or Excel, and share a link that opens the report again.
- **The attribution** on every page and in every export, and a link to this repository.

## The data

- **A monthly load from NHSBSA's open data portal.** Each month is downloaded, staged, aggregated beside the live data, checked against staging, and swapped in in one transaction, which drops the oldest month. A month the portal publishes again is reloaded.
- **PostgreSQL 18:** one partition a month, covering indexes, and rollup tables for the app's views, built by numbered SQL migrations.

## Quality

- **Tests** against a database the real loader builds from real EPD rows (eight prescribers from one real month, repeated as thirteen months with scaled measures), checked against totals computed independently, browser flows with shinytest2, and an 85% coverage gate in CI.
- **`check_plans()`** checks each of the app's queries for index-only reads, pruned partitions and its time, nightly in production; `docs/benchmarks.md` has the measurements.

## Running it

- **A demo in one command,** with Docker: the published image, PostgreSQL and the test fixtures.
- **Production on Coolify,** with the scheduled monthly load and the nightly check; `docs/server.md` sets it up, failure emails and deploys from CI included, and `docs/runbook.md` operates it.
