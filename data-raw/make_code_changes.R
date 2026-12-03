# Adds one year's BNF code changes to inst/extdata/bnf_code_changes.csv (spec
# section 4, step 9; P6-06), from the spreadsheet NHSBSA publishes with its
# notice "BNF version changes January <year>" (docs/dataset.md, "Codes change
# each January"). Run from the repository root in the rstudio container, once
# a year (docs/runbook.md):
#
#   Rscript data-raw/make_code_changes.R <spreadsheet.xlsx> <YYYYMM>
#
# <YYYYMM> is the first month published with the new codes: 202601 for the
# list of January 2026. The spreadsheet has one row per presentation, with its
# name, its code up to December and its code from January. A presentation that
# is new, with no old code, is left out. The year's rows replace any the file
# already has for that month, and the whole list is checked as the loader
# checks it, so that a list it would refuse is never written.

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 2L || !grepl("^[0-9]{6}$", args[2])) {
  stop("Usage: Rscript data-raw/make_code_changes.R <spreadsheet.xlsx> <YYYYMM>", call. = FALSE)
}
pkgload::load_all(".", quiet = TRUE)

sheet <- openxlsx2::read_xlsx(args[1])
column <- function(pattern, what) {
  found <- grep(pattern, names(sheet), ignore.case = TRUE)
  if (length(found) != 1L) {
    stop(
      "The spreadsheet must have one column for ", what, "; its columns are: ",
      toString(names(sheet)), ".",
      call. = FALSE
    )
  }
  trimws(as.character(sheet[[found]]))
}
year <- data.frame(
  changed = as.integer(args[2]),
  old_code = column("^(current|old).*code", "the old code"),
  new_code = column("^new.*code", "the new code"),
  bnf_description = column("name", "the presentation's name")
)
year <- year[!is.na(year$old_code) & nzchar(year$old_code), ]

path <- file.path("inst", "extdata", "bnf_code_changes.csv")
columns <- c("integer", "character", "character", "character")
kept <- utils::read.csv(path, colClasses = columns, na.strings = character(), encoding = "UTF-8")
changes <- rbind(kept[kept$changed != year$changed[1], ], year)
changes <- changes[order(changes$changed, changes$old_code, changes$new_code), ]
rownames(changes) <- NULL
changes <- check_code_changes(changes)
changes$bnf_description[is.na(changes$bnf_description)] <- ""

con <- file(path, open = "wb", encoding = "UTF-8")
utils::write.csv(changes, con, row.names = FALSE, eol = "\n")
close(con)
message(
  "Wrote ", nrow(year), " changes of ", args[2], " to ", path, ": ", nrow(changes), " in all, ",
  sum(duplicated(year$old_code)), " of this year's from an old code that became two."
)
