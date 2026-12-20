# The background workers (P4-07): a fetch run on a mirai daemon, as an
# export's fetches run, on the daemon's own connection; the daemons' start and
# stop, and the timing lines they leave in the app's output.

# Runs one of the fetch functions on a daemon, on its connection, and gives
# back its result, or the error value mirai gives for a failure
on_worker <- function(name, ...) {
  mirai::call_mirai(mirai::mirai(
    do.call(getExportedValue("prexp", name), c(list(asNamespace("prexp")$worker$con), args)),
    name = name, args = list(...)
  ))$data
}

# The script's lines that fetch the window on its worker and say how it went
worker_window <- c(
  "m <- mirai::mirai(asNamespace('prexp')$fetch_window(asNamespace('prexp')$worker$con))",
  "failed <- mirai::is_error_value(mirai::call_mirai(m)$data)",
  "cat('STATUS', if (failed) 'error' else 'success', '\\n')"
)

# Runs `code` in an Rscript of its own, with the package loaded and one worker
# started on `dbname`, and gives back the lines of its standard output, where
# the worker's go too
run_with_worker <- function(code, dbname, before = character()) {
  script <- tempfile(fileext = ".R")
  out <- tempfile(fileext = ".log")
  load <- if (pkgload::is_dev_package("prexp")) deparse(worker_setup()) else "library(prexp)"
  writeLines(c(
    load,
    "ns <- asNamespace('prexp')",
    before,
    sprintf(
      "ns$start_workers(1L, setup = quote(%s), dbname = '%s')",
      paste(deparse(worker_setup()), collapse = " "), dbname
    ),
    code,
    "ns$stop_workers()"
  ), script)
  processx::run(
    file.path(R.home("bin"), "Rscript"), script,
    env = c(
      "current", PREXP_LOG = "on", PREXP_DB_NAME = dbname,
      R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep)
    ),
    stdout = out, stderr = "|", timeout = 180
  )
  readLines(out)
}

timing_lines <- function(lines) grep("{\"time\":", lines, fixed = TRUE, value = TRUE)

test_that("a worker connects as the app", {
  dbname <- local_fixture_db()
  app <- local_test_db("app", dbname = dbname)
  worker_connect(dbname)
  withr::defer({
    DBI::dbDisconnect(worker$con)
    worker$con <- NULL
  })
  expect_identical(fetch_window(worker$con), fetch_window(app))
  expect_identical(
    DBI::dbGetQuery(worker$con, "SELECT current_user AS u")$u,
    DBI::dbGetQuery(app, "SELECT current_user AS u")$u
  )
})

test_that("a daemon fetches on its own connection, and stops with the workers", {
  dbname <- local_fixture_db()
  app <- local_test_db("app", dbname = dbname)
  owner <- local_test_db("owner", dbname = dbname)
  own <- DBI::dbGetQuery(app, "SELECT pg_backend_pid() AS pid")$pid
  connected <- "
    SELECT count(*)::int4 AS n FROM pg_stat_activity
    WHERE datname = current_database() AND application_name = 'prexp-app' AND pid <> $1"
  workers_connected <- function() DBI::dbGetQuery(owner, connected, params = list(own))$n
  start_workers(1L, setup = worker_setup(), dbname = dbname)
  withr::defer(stop_workers())
  expect_identical(workers_connected(), 1L)
  expect_identical(on_worker("fetch_window"), fetch_window(app))
  # A fetch with arguments
  chemical <- id_of(app, "chemical", "0212000B0")
  loaded <- fetch_window(app)
  span <- c(loaded$first_month, loaded$last_month)
  expect_identical(
    on_worker("fetch_drug_series", "chemical", chemical, span, "items"),
    fetch_drug_series(app, "chemical", chemical, span, "items")
  )
  # A fetch that fails comes back as an error
  failed <- on_worker("fetch_practice_profile", NA)
  expect_true(mirai::is_error_value(failed))
  expect_match(as.character(failed), "`practice_id` must be one id", fixed = TRUE)
  # Stopping the workers closes their connections
  stop_workers()
  expect_identical(mirai::status()$connections, 0L)
  for (i in 1:50) {
    if (workers_connected() == 0L) break
    Sys.sleep(0.1)
  }
  expect_identical(workers_connected(), 0L)
  # No daemons for none
  expect_identical(start_workers(0L), 0L)
})

test_that("workers that cannot connect stop the start, and leave no daemon", {
  dbname <- local_fixture_db()
  local_test_db("app", dbname = dbname)
  expect_error(
    start_workers(1L, setup = worker_setup(), dbname = "prexp_no_such_database"),
    "A background worker could not start"
  )
  expect_identical(mirai::status()$connections, 0L)
})

test_that("a fetch on a worker leaves exactly one whole timing line", {
  dbname <- local_fixture_db()
  local_test_db("app", dbname = dbname)
  lines <- run_with_worker(worker_window, dbname)
  expect_true("STATUS success " %in% lines)
  timing <- timing_lines(lines)
  expect_length(timing, 1L)
  record <- jsonlite::fromJSON(timing)
  expect_identical(record[["function"]], "fetch_window")
  expect_identical(record$rows, 1L)
  # As timing_summary() reads it back
  out <- withr::local_tempfile(fileext = ".log")
  writeLines(lines, out)
  expect_identical(timing_summary(out)$count, 1L)
})

test_that("the workers log with the app's key, and not at all when its log is off", {
  dbname <- local_fixture_db()
  local_test_db("app", dbname = dbname)
  # Without PREXP_LOG_KEY, the app's key, which it draws, is the workers' too:
  # the same request logs the same hash in every process
  lines <- run_with_worker(
    c(
      sprintf("con <- ns$db_connect('app', dbname = '%s')", dbname),
      "invisible(ns$fetch_window(con))",
      worker_window
    ),
    dbname, before = "Sys.unsetenv('PREXP_LOG_KEY')"
  )
  records <- lapply(timing_lines(lines), jsonlite::fromJSON)
  expect_length(records, 2L)
  expect_identical(records[[1]]$args, records[[2]]$args)
  # The log off in the app is off in its workers, whatever their environment
  lines <- run_with_worker(worker_window, dbname, before = "Sys.setenv(PREXP_LOG = 'off')")
  expect_true("STATUS success " %in% lines)
  expect_length(timing_lines(lines), 0L)
})
