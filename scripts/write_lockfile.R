# Write renv.lock: the R version and the exact package versions the live
# app runs on.
#
# Run from the project root: Rscript scripts/write_lockfile.R
#
# rsconnect bundles the package versions installed on the deploying
# machine, and shinyapps.io installs those versions. This script records
# them in renv.lock so that a copy built from the repository can use the
# same environment:
#   install.packages("renv")
#   renv::restore(lockfile = "renv.lock")
#
# scripts/deploy.R runs this script after each successful deploy, so the
# lock file in the "Record deploy" commit matches the live app.
#
# renv.lock is not in the deploy bundle (scripts/deploy.R lists the bundled
# files), so it does not change how rsconnect resolves packages. The project
# does not use an renv project library: nothing here activates renv.
if (basename(getwd()) == "scripts") setwd("..")
if (!requireNamespace("renv", quietly = TRUE))
  stop("write_lockfile: install the renv package first.", call. = FALSE)

# The packages the app loads are the ones listed in install.R (kept in sync
# with app.R and R/, see the note there). renv adds their dependencies.
src  <- readLines("install.R", warn = FALSE)
hits <- regmatches(src, regexpr('^\\s*"[A-Za-z][A-Za-z0-9.]*"', src, perl = TRUE))
pkgs <- unique(gsub('[\\s"]', "", hits, perl = TRUE))
if (length(pkgs) < 10)
  stop("write_lockfile: could not read the package list from install.R.", call. = FALSE)

missing <- pkgs[!vapply(pkgs, requireNamespace, logical(1), quietly = TRUE)]
if (length(missing))
  stop("write_lockfile: not installed: ", paste(missing, collapse = ", "), call. = FALSE)

lock <- renv::lockfile_create(packages = pkgs, prompt = FALSE, project = getwd())
invisible(renv::lockfile_write(lock, file = "renv.lock"))
message(sprintf("write_lockfile: renv.lock written (R %s, %d packages).",
                lock$R$Version, length(lock$Packages)))
