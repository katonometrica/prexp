# Presentations whose BNF code changed (spec section 4, step 9; P6-06).
#
# NHSBSA changes some presentation codes with each January's data, and EPD
# keeps the old code in the months before (docs/dataset.md). The package ships
# NHSBSA's lists of those changes, inst/extdata/bnf_code_changes.csv. After a
# load, join_codes() moves the earlier months' rows of an old code to its new
# one and rebuilds those months' rollups, so that a presentation and its
# chemical substance are one series across the change. Its SQL is the file
# join_codes.sql in inst/sql/load/.

#' NHSBSA's lists of BNF presentation codes that changed
#'
#' Read from `inst/extdata/bnf_code_changes.csv`, which
#' `data-raw/make_code_changes.R` writes from the spreadsheet NHSBSA publishes
#' each year. Every row is checked: a list that cannot be trusted stops the
#' join, and the months stay as they were published.
#'
#' @return A data frame with `changed` (the first month published with the new
#'   code, as `YYYYMM`), `old_code`, `new_code` and `bnf_description` (the
#'   presentation's name in NHSBSA's list).
#' @noRd
code_changes <- function() {
  path <- system.file("extdata", "bnf_code_changes.csv", package = "prexp", mustWork = TRUE)
  check_code_changes(utils::read.csv(
    path,
    colClasses = c("integer", "character", "character", "character"), na.strings = character(),
    encoding = "UTF-8"
  ))
}

# A list of changes with its columns, months and codes checked
check_code_changes <- function(changes) {
  columns <- c("changed", "old_code", "new_code", "bnf_description")
  if (!identical(names(changes), columns)) {
    stop("The list of code changes must have the columns ", toString(columns), ".", call. = FALSE)
  }
  code <- "^[0-9A-Z]{11,15}$"
  bad <- is.na(changes$changed) | changes$changed < 201401L | !(changes$changed %% 100L) %in% 1:12 |
    !grepl(code, changes$old_code) | !grepl(code, changes$new_code) |
    changes$old_code == changes$new_code
  if (any(bad)) {
    stop(
      "The list of code changes has ", sum(bad), " rows with a month that is not YYYYMM, a code ",
      "that is not 11 to 15 capital letters and digits, or the same code twice: row ",
      toString(utils::head(which(bad), 5L)), ".",
      call. = FALSE
    )
  }
  if (anyDuplicated(changes[c("changed", "old_code", "new_code")]) > 0L) {
    stop("The list of code changes has a change twice.", call. = FALSE)
  }
  changes$bnf_description[!nzchar(changes$bnf_description)] <- NA_character_
  changes
}

# Januaries whose data NHSBSA published with no code changed: none so far. A
# January that is neither here nor in the list is one whose list has not been
# added to the package (docs/runbook.md, Routine).
januaries_without_changes <- function() integer()

#' The Januaries in the window whose list of code changes is missing
#'
#' NHSBSA changes codes with January's data, so a January loaded after another
#' month needs its list for the months before it to be joined: rows in the
#' package's list, or the month among [januaries_without_changes()]. A January
#' that is the window's first month has nothing before it to join.
#'
#' @param con A connection that can read `core.load_log`.
#' @param listed The months the package has a list for.
#' @return The months, as `YYYYMM`; none when no list is missing.
#' @noRd
unlisted_januaries <- function(con, listed = code_changes()$changed) {
  later <- loaded_months(con)[-1L]
  setdiff(later[later %% 100L == 1L], c(listed, januaries_without_changes()))
}

# What a run says while a January's list is missing
unlisted_text <- function(unlisted) {
  paste0(
    "NHSBSA's list of the BNF codes that changed with ", toString(unlisted),
    " is not in the package: the presentations whose code changed then are not joined, and ",
    "show as two series. Add it (docs/runbook.md, Routine)."
  )
}

#' Join the months of presentations whose code changed
#'
#' On an owner connection, with the load lock held. In one transaction: makes
#' `core.presentation_change` the package's list; finds the live months that
#' still hold rows under an old code whose new code has been published; moves
#' those rows, rebuilds each of those months' rollups and checks its totals
#' ([join_month()]); and deletes the dimension rows of old codes that no live
#' month uses any more. The app sees all of it or none, and its cache starts
#' afresh, because `joined_at` is part of the window it is keyed on.
#'
#' Running it again does nothing: a month's rows are under the new code. After
#' the commit the months' partitions and the rollups are vacuumed; a failure
#' there is only a warning, as after a swap.
#'
#' Last it says which January in the window has no list of its changes, if one
#' has ([unlisted_januaries()]): those changes are not joined.
#'
#' @param con An owner connection.
#' @return A data frame with one row per month joined: `year_month` and
#'   `rows`, the rows that changed presentation; invisibly.
#' @noRd
join_codes <- function(con) {
  sql <- load_statements("join_codes")
  changes <- code_changes()
  quiet_notices(con)
  joined <- DBI::dbWithTransaction(con, {
    DBI::dbExecute(con, sql[["drop_tables"]], immediate = TRUE)
    DBI::dbWriteTable(con, "code_change_file", changes, temporary = TRUE)
    if (DBI::dbGetQuery(con, sql[["list_differs"]])$rows > 0L) {
      DBI::dbExecute(con, sql[["clear_list"]], immediate = TRUE)
      DBI::dbExecute(con, sql[["fill_list"]], immediate = TRUE)
    }
    DBI::dbExecute(con, sql[["pairs"]], immediate = TRUE)
    months <- DBI::dbGetQuery(con, sql[["months"]])$year_month
    rows <- vapply(months, function(ym) join_month(con, ym), numeric(1))
    chemicals <- DBI::dbGetQuery(con, sql[["drop_replaced"]])$chemical_id
    if (length(chemicals) > 0L) {
      DBI::dbExecute(
        con, sql[["drop_empty_chemicals"]],
        params = list(paste0("{", paste(unique(chemicals), collapse = ","), "}"))
      )
    }
    data.frame(year_month = as.integer(months), rows = as.numeric(rows))
  })
  # dbWithTransaction() rolls back on an interrupt and returns NULL
  if (is.null(joined)) {
    stop("Joining the presentations whose code changed was interrupted and rolled back.",
         call. = FALSE)
  }
  if (nrow(joined) > 0L) {
    message(sprintf(
      "Joined presentations whose code changed: %.0f rows moved to new codes in %s",
      sum(joined$rows), toString(joined$year_month)
    ))
    not_vacuumed <- function(e) {
      warning(
        "The months are joined, but ", toString(joined$year_month), " and the rollups were ",
        "not vacuumed: ", conditionMessage(e),
        call. = FALSE
      )
    }
    tryCatch(
      {
        for (ym in joined$year_month) {
          DBI::dbExecute(con, month_statements("join_codes", ym)[["vacuum_month"]],
                         immediate = TRUE)
        }
        refresh_after_swap(con)
      },
      error = not_vacuumed, interrupt = not_vacuumed
    )
  }
  unlisted <- unlisted_januaries(con, changes$changed)
  if (length(unlisted) > 0L) {
    message(unlisted_text(unlisted))
  }
  invisible(joined)
}

#' Move one month's rows to their new codes
#'
#' Inside [join_codes()]'s transaction. Moves the rows, rebuilds the month's
#' three rollups from its rows, and widens `first_seen` of the new codes and
#' their chemical substances. The month's totals must not change, and each
#' rollup must add up to the fact table: anything else stops with an error,
#' which rolls the whole join back.
#'
#' @param con The owner connection, in a transaction, with `pg_temp.join_pairs`.
#' @param year_month The month, as `YYYYMM`.
#' @return The rows that changed presentation.
#' @noRd
join_month <- function(con, year_month) {
  ym <- check_year_month(year_month)
  sql <- month_statements("join_codes", ym)
  run <- function(name) DBI::dbExecute(con, sql[[name]], immediate = TRUE)
  before <- DBI::dbGetQuery(con, sql[["totals"]])
  run("drop_ids")
  run("month_ids")
  moved <- DBI::dbGetQuery(con, sql[["move_rows"]])$moved
  swap <- month_statements("swap_month", ym)
  for (rollup in c("presentation", "chemical", "practice")) {
    DBI::dbExecute(con, swap[[paste0("delete_", rollup)]], immediate = TRUE)
    run(paste0("rollup_", rollup))
  }
  after <- DBI::dbGetQuery(con, sql[["totals"]])
  measures <- c("items", "total_quantity", "adq_usage", "nic", "actual_cost")
  problems <- character()
  for (measure in measures) {
    fact <- paste0("fact_", measure)
    if (!identical(before[[fact]], after[[fact]])) {
      problems <- c(problems, sprintf(
        "%s summed to %s before and %s after", measure, before[[fact]], after[[fact]]
      ))
    }
    for (rollup in c("presentation", "chemical", "practice")) {
      column <- paste0(rollup, "_", measure)
      if (column %in% names(after) && !identical(after[[column]], after[[fact]])) {
        problems <- c(problems, sprintf(
          "%s sums to %s in the %s rollup and %s in the fact table",
          measure, after[[column]], rollup, after[[fact]]
        ))
      }
    }
  }
  if (length(problems) > 0L) {
    stop(
      "Joining the codes of ", ym, " failed its check: ", paste(problems, collapse = "; "),
      ". Nothing was changed.",
      call. = FALSE
    )
  }
  run("widen_presentations")
  run("widen_chemicals")
  DBI::dbExecute(con, sql[["joined_log"]], params = list(moved))
  moved
}

#' Join the months of presentations whose BNF code changed
#'
#' NHSBSA changes some presentation codes with each January's data, and the
#' dataset keeps the old code in the months before. This moves those months'
#' rows to the new code, with NHSBSA's list of the changes, which the package
#' ships, so that a presentation and its chemical substance are one series
#' across the change (spec section 4). [load_month()] and [load_latest()] run
#' it after their loads; run it by hand after a release that brings a new
#' list. With nothing to join it does nothing.
#'
#' The package needs NHSBSA's list for each January in the window that has a
#' month before it. While one is missing, the join says so in a message, and
#' the changes of that January stay as published, two series each.
#'
#' An advisory lock keeps it from running while a load does.
#'
#' @param dbname Database name; defaults to `PREXP_DB_NAME`.
#' @return A data frame with one row per month joined: `year_month` and
#'   `rows`, the rows that changed presentation; invisibly.
#' @export
join_code_changes <- function(dbname = NULL) {
  loader <- db_connect("loader", dbname = dbname, check_interrupts = TRUE)
  on.exit(DBI::dbDisconnect(loader), add = TRUE)
  lock_loads(loader)
  owner <- db_connect("owner", dbname = dbname, check_interrupts = TRUE)
  on.exit(DBI::dbDisconnect(owner), add = TRUE)
  join_codes(owner)
}
