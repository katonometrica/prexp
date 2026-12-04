# Presentations whose BNF code changed (spec section 4, step 9; P6-06): the
# list the package ships, and the join that moves the earlier months' rows of
# an old code to its new one. The months are fixture months, cut so that a
# presentation changes code between two of them, and the expected tables come
# from the oracle's own sums over the same rows, recoded by hand.

# The list a test joins with, in place of the package's
local_code_changes <- function(changed, old_code, new_code, env = parent.frame()) {
  changes <- data.frame(
    changed = as.integer(changed), old_code = old_code, new_code = new_code,
    bnf_description = "A test change"
  )
  testthat::local_mocked_bindings(code_changes = function() changes, .env = env)
}

# Two presentations of different chemical substances, each prescribed by more
# than one practice, some of them the same, in every fixture month: the first
# plays the old code and the second the new one
recoded_pair <- function() {
  fact <- oracle_fact(202512L)
  practices <- split(fact$practice_code, fact$bnf_code)
  codes <- names(practices)[lengths(practices) > 1L]
  chemical <- fact$chemical_code[match(codes, fact$bnf_code)]
  for (old in codes) {
    for (new in codes[chemical != chemical[codes == old]]) {
      if (length(intersect(practices[[old]], practices[[new]])) > 0L) {
        return(list(old = old, new = new))
      }
    }
  }
  stop("The fixtures have no such pair.")
}

# A fixture month's rows without some presentations, as a source file
cut_fixture <- function(ym, without, env = parent.frame()) {
  rows <- read_fixture(ym)
  rows <- rows[!rows$BNF_PRESENTATION_CODE %in% without, ]
  fields <- lapply(epd_columns()$name, function(column) {
    if (column == "ITEMS") {
      rows[[column]]
    } else {
      paste0('"', gsub('"', '""', rows[[column]], fixed = TRUE), '"')
    }
  })
  local_source_file(
    c(source_header(), do.call(paste, c(fields, sep = ","))),
    zip = FALSE, name = sprintf("EPD_SNOMED_%d", ym), env = env
  )
}

# The oracle's rows of some months, each month without some presentations
# (`without`, named by month), then recoded as the join should leave them:
# before `changed`, the old code's rows are the new code's, with its chemical
recoded_rows <- function(months, pair, changed, without = list()) {
  rows <- oracle_rows(months)
  for (ym in names(without)) {
    rows <- rows[!(rows$year_month == as.integer(ym) & rows$bnf_code %in% without[[ym]]), ]
  }
  chemical <- oracle_rows(202512L)
  chemical <- chemical$chemical_code[match(pair$new, chemical$bnf_code)]
  moved <- rows$year_month < changed & rows$bnf_code == pair$old
  rows$bnf_code[moved] <- pair$new
  rows$chemical_code[moved] <- chemical
  rows
}

# Every loaded table equals the oracle's sums over these rows
expect_loaded_as_rows <- function(con, rows) {
  fact <- oracle_sum(
    rows, c("year_month", "practice_code", "bnf_code", "region_code", "chemical_code"),
    all_measures
  )
  expect_same_rows(
    loaded_fact(con), oracle_text(fact), c("year_month", "practice_code", "bnf_code")
  )
  expect_same_rows(
    loaded_presentation_month(con),
    oracle_text(oracle_sum(
      fact, c("year_month", "bnf_code", "region_code"), all_measures,
      count = "practices", distinct = "practice_code"
    )),
    c("year_month", "bnf_code", "region_code")
  )
  expect_same_rows(
    loaded_chemical_month(con),
    oracle_text(oracle_sum(
      fact, c("year_month", "chemical_code", "region_code"),
      c("items", "adq_usage", "nic", "actual_cost"), count = "practices", distinct = "practice_code"
    )),
    c("year_month", "chemical_code", "region_code")
  )
  expect_same_rows(
    loaded_practice_month(con),
    oracle_text(oracle_sum(
      fact, c("year_month", "practice_code"), c("items", "nic", "actual_cost"),
      count = "presentations", distinct = "bnf_code"
    )),
    c("year_month", "practice_code")
  )
}

test_that("the package's list is NHSBSA's, and a bad list is refused (no database)", {
  changes <- code_changes()
  expect_identical(names(changes), c("changed", "old_code", "new_code", "bnf_description"))
  # January 2026: 116 presentations with an old code; six old codes became two
  expect_identical(sum(changes$changed == 202601L), 116L)
  split <- table(changes$old_code[changes$changed == 202601L])
  expect_identical(sum(split == 2L), 6L)
  expect_identical(max(split), 2L)
  # No code is on both sides of the list
  expect_length(intersect(changes$old_code, changes$new_code), 0L)
  expect_false(anyNA(changes$bnf_description))

  good <- changes[1:2, ]
  expect_identical(check_code_changes(good), good)
  bad <- function(column, value, message) {
    rows <- good
    rows[[column]][2] <- value
    expect_error(check_code_changes(rows), message, fixed = TRUE)
  }
  bad("changed", 202613L, "row 2")
  bad("changed", NA_integer_, "row 2")
  bad("old_code", "0302000c0aabxbx", "row 2")
  bad("new_code", "0302", "row 2")
  bad("new_code", good$old_code[2], "row 2")
  expect_error(check_code_changes(good[c(1, 1), ]), "a change twice")
  expect_error(check_code_changes(good[c(2, 1, 3, 4)]), "must have the columns")
})

test_that("a presentation whose code changed is one series, under the new code", {
  pair <- recoded_pair()
  local_code_changes(202601L, pair$old, pair$new)
  dbname <- local_migrated_db()
  # The old code alone in 202511; both in 202512; the new code alone from 202601
  without <- list("202511" = pair$new, "202601" = pair$old, "202602" = pair$old)
  months <- c(202511L, 202512L, 202601L, 202602L)
  messages <- character()
  for (ym in months) {
    file <- if (ym == 202512L) fixture_file(ym) else cut_fixture(ym, without[[as.character(ym)]])
    messages <- c(
      messages, testthat::capture_messages(load_month(ym, file = file, dbname = dbname))
    )
  }
  # Nothing to join until the new code is published, in 202601; then both
  # earlier months at once
  joined <- grep("^Joined presentations", messages, value = TRUE)
  expect_length(joined, 1L)
  expect_match(joined, "rows moved to new codes in 202511, 202512\n$")

  con <- local_test_db("owner", dbname = dbname)
  expect_loaded_as_rows(con, recoded_rows(months, pair, 202601L, without))
  # The old code's dimension row is gone, and the new code was first seen in
  # the earliest month joined
  codes <- DBI::dbGetQuery(
    con, "
    SELECT bnf_code, first_seen, last_seen FROM core.dim_presentation
    WHERE bnf_code = ANY ($1::text[])",
    params = list(paste0("{", pair$old, ",", pair$new, "}"))
  )
  expect_identical(codes$bnf_code, pair$new)
  expect_identical(c(codes$first_seen, codes$last_seen), c(202511L, 202602L))
  # A chemical substance is kept exactly while it has a presentation
  chemicals <- DBI::dbGetQuery(con, "
    SELECT c.chemical_code, EXISTS (
      SELECT 1 FROM core.dim_presentation p WHERE p.chemical_id = c.chemical_id
    ) AS used FROM core.dim_chemical c")
  expect_true(all(chemicals$used))
  rows <- recoded_rows(months, pair, 202601L, without)
  expect_setequal(chemicals$chemical_code, unique(rows$chemical_code))

  # The log says which months were joined, and the app's cache key moved
  log <- DBI::dbGetQuery(con, "
    SELECT year_month, joined_rows::float8 AS joined_rows, joined_at, finished_at
    FROM core.load_log WHERE status = 'loaded' ORDER BY year_month")
  before <- oracle_fact(c(202511L, 202512L))
  before <- before[before$bnf_code == pair$old, ]
  expect_identical(log$joined_rows, c(as.numeric(table(before$year_month)), NA, NA))
  expect_identical(is.na(log$joined_at), c(FALSE, FALSE, TRUE, TRUE))
  window <- DBI::dbGetQuery(con, "SELECT loaded_at FROM app.v_window")
  expect_identical(
    as.numeric(window$loaded_at),
    max(as.numeric(c(log$joined_at, log$finished_at)), na.rm = TRUE)
  )
  # The join came after the load that published the new code: the key moved
  # again, after the one sessions could have cached unjoined months under
  expect_true(all(log$joined_at[1:2] > log$finished_at[3]))

  # A link that names the old code opens the new one, and the search lists
  # the presentation once
  app <- local_test_db("app", dbname = dbname)
  subject <- fetch_subject(app, "presentation", pair$old)
  expect_identical(subject$code, pair$new)
  expect_identical(subject$id, fetch_subject(app, "presentation", pair$new)$id)
  found <- fetch_search_drugs(app, pair$old, 20L)
  expect_identical(nrow(found), 0L)

  # Again: nothing to do, and nothing changes
  state <- core_state(con)
  expect_silent(again <- join_code_changes(dbname))
  expect_identical(nrow(again), 0L)
  expect_identical(core_state(con), state)

  # A month loaded again comes back under the old code and is joined again
  messages <- testthat::capture_messages(
    load_month(202511L, file = cut_fixture(202511L, pair$new), dbname = dbname)
  )
  expect_match(messages, "rows moved to new codes in 202511\n$", all = FALSE)
  expect_loaded_as_rows(con, rows)
  expect_identical(sort(core_state(con)$presentations$bnf_code),
                   sort(state$presentations$bnf_code))
})

test_that("an old code still published after the change keeps its later months", {
  # The fixtures hold both codes in every month: the months before the change
  # are joined, and the others stay as published
  pair <- recoded_pair()
  local_code_changes(202601L, pair$old, pair$new)
  months <- c(202512L, 202601L)
  dbname <- local_loaded_db(months)
  con <- local_test_db("owner", dbname = dbname)
  expect_loaded_as_rows(con, recoded_rows(months, pair, 202601L))
  kept <- DBI::dbGetQuery(
    con, "SELECT first_seen, last_seen FROM core.dim_presentation WHERE bnf_code = $1",
    params = list(pair$old)
  )
  expect_identical(c(kept$first_seen, kept$last_seen), c(202512L, 202601L))
  app <- local_test_db("app", dbname = dbname)
  expect_identical(fetch_subject(app, "presentation", pair$old)$code, pair$old)
})

test_that("a change is not joined before its new code is published, or without one answer", {
  pair <- recoded_pair()
  months <- c(202512L, 202601L)
  dbname <- local_loaded_db(months)
  con <- local_test_db("owner", dbname = dbname)
  unchanged <- function() {
    expect_silent(joined <- join_code_changes(dbname))
    expect_identical(nrow(joined), 0L)
    expect_loaded_as_oracle(con, months)
  }
  # The new code was last seen before the change: not published with it yet.
  # The list is February's alone, and January's is not what is tested here.
  local_code_changes(202602L, pair$old, pair$new)
  testthat::with_mocked_bindings(unchanged(), januaries_without_changes = function() 202601L)
  # One old code, two new ones
  third <- setdiff(oracle_fact(202512L)$bnf_code, unlist(pair))[1]
  local_code_changes(202601L, c(pair$old, pair$old), c(pair$new, third))
  unchanged()
  # A code on both sides of the list
  local_code_changes(202601L, c(pair$old, pair$new), c(pair$new, third))
  unchanged()
  # The table follows the list all the same
  listed <- DBI::dbGetQuery(con, "
    SELECT old_code, new_code FROM core.presentation_change ORDER BY old_code, new_code")
  expect_identical(listed$old_code, sort(c(pair$old, pair$new)))
})

test_that("a join that fails its check changes nothing, and the month stays loaded", {
  pair <- recoded_pair()
  dbname <- local_loaded_db(202512L)
  con <- local_test_db("owner", dbname = dbname)
  local_code_changes(202601L, pair$old, pair$new)
  # A rollup statement that loses a measure: the totals no longer agree
  broken <- load_statements("join_codes")
  broken[["rollup_practice"]] <- sub(
    "sum(f.items)::int8", "0::int8", broken[["rollup_practice"]], fixed = TRUE
  )
  real <- load_statements
  testthat::local_mocked_bindings(
    load_statements = function(file) if (file == "join_codes") broken else real(file)
  )
  expect_error(
    suppressMessages(load_fixture(202601L, dbname)),
    paste0(
      "202601 is loaded, but joining the presentations whose code changed failed: Joining ",
      "the codes of 202512 failed its check: items sums to 0 in the practice rollup"
    ),
    fixed = TRUE
  )
  expect_identical(load_log(con)$status, c("loaded", "loaded"))
  expect_loaded_as_oracle(con, c(202512L, 202601L))
  staged <- DBI::dbGetQuery(con, "SELECT count(*)::int4 AS n FROM raw.epd_staging")$n
  expect_identical(staged, 0L)
})

test_that("load_latest() joins with a new list when there is no month to load", {
  pair <- recoded_pair()
  months <- c(202512L, 202601L)
  dbname <- local_loaded_db(months)
  local_portal(withr::local_tempdir(), published = months)
  local_code_changes(202601L, pair$old, pair$new)
  messages <- testthat::capture_messages(load_latest(dbname = dbname))
  expect_match(messages, "^Nothing to load", all = FALSE)
  expect_match(messages, "rows moved to new codes in 202512\n$", all = FALSE)
  con <- local_test_db("owner", dbname = dbname)
  expect_loaded_as_rows(con, recoded_rows(months, pair, 202601L))
})

test_that("a January without its list fails the run that loads a month, and no other", {
  pair <- recoded_pair()
  dbname <- local_loaded_db(202512L)
  con <- local_test_db("owner", dbname = dbname)
  dir <- withr::local_tempdir()
  # The package has another year's list only
  local_code_changes(202501L, pair$old, pair$new)
  missing <- "NHSBSA's list of the BNF codes that changed with 202601 is not in the package"

  # January's month arrives: it is loaded as published, and then the run fails
  local_portal(dir, published = c(202512L, 202601L))
  expect_error(
    suppressMessages(load_latest(dbname = dbname)),
    paste("202601 is loaded, but", missing),
    fixed = TRUE
  )
  expect_identical(load_log(con)$status, c("loaded", "loaded"))
  expect_loaded_as_oracle(con, c(202512L, 202601L))

  # A run with nothing to load says so and does not fail, nor does the join
  messages <- testthat::capture_messages(done <- load_latest(dbname = dbname))
  expect_identical(nrow(done), 0L)
  expect_match(messages, "^Nothing to load", all = FALSE)
  expect_match(messages, missing, fixed = TRUE, all = FALSE)
  expect_message(join_code_changes(dbname), missing, fixed = TRUE)

  # A January that NHSBSA published with no code changed needs no list
  testthat::with_mocked_bindings(
    expect_silent(join_code_changes(dbname)),
    januaries_without_changes = function() 202601L
  )

  # The month after it fails too, while the list is missing
  local_portal(dir, published = c(202512L, 202601L, 202602L))
  expect_error(
    suppressMessages(load_latest(dbname = dbname)),
    paste("202602 is loaded, but", missing),
    fixed = TRUE
  )
  expect_loaded_as_oracle(con, c(202512L, 202601L, 202602L))

  # With the list in the package, a run joins and has nothing more to say
  local_code_changes(202601L, pair$old, pair$new)
  messages <- testthat::capture_messages(load_latest(dbname = dbname))
  expect_match(messages, "rows moved to new codes in 202512\n$", all = FALSE)
  expect_false(any(grepl("not in the package", messages, fixed = TRUE)))
})

test_that("a January that starts the window, or an empty one, needs no list", {
  dbname <- local_migrated_db()
  con <- local_test_db("loader", dbname = dbname)
  expect_identical(unlisted_januaries(con, 202501L), integer())
  for (ym in c(202601L, 202602L)) {
    suppressMessages(load_fixture(ym, dbname))
  }
  # Nothing is before January, so nothing is left unjoined
  expect_identical(unlisted_januaries(con, 202501L), integer())
  pair <- recoded_pair()
  local_code_changes(202501L, pair$old, pair$new)
  expect_silent(join_code_changes(dbname))
})

test_that("two joins, or a join and a load, never run at once", {
  dbname <- local_migrated_db()
  other <- local_test_db("loader", dbname = dbname)
  lock_loads(other)
  expect_error(join_code_changes(dbname), "Another load is running", fixed = TRUE)
})
