# Run from project root: Rscript scripts/deploy.R
if (basename(getwd()) == "scripts") setwd("..")

# ---------------------------------------------------------------------------
# Deploy gate (2026-09-17, plan B7). Three things must hold before a bundle
# is uploaded; each has bitten once.
#
#  1. The audit passes. It includes F46, which fails when the translator's
#     generated prompt files no longer match the defaults master or the
#     template layout, i.e. when scripts/build_translator_kit.R was not
#     re-run after a change to either.
#  2. The working tree is clean. rsconnect bundles the WORKING TREE, not the
#     commit, so uncommitted edits would go live unrecorded.
#  3. Nothing in translator_prompts/ or www/ is modified or untracked: a
#     regenerated prompt that was not committed would ship without a trace.
#
# Set DEPLOY_SKIP_GATE=1 to bypass, and say why in the commit that follows.
# ---------------------------------------------------------------------------
if (!identical(Sys.getenv("DEPLOY_SKIP_GATE", ""), "1")) {
  # 2026-11-01: a passing audit stamps the tree it ran on (scripts/tree_hash.R);
  # when the stamp matches the tree about to be bundled and is less than a
  # day old, the audit is not run again (it took 7 to 8 of a deploy's 10
  # minutes, on code that had just passed it).
  source("scripts/tree_hash.R", local = TRUE)
  stamped <- tryCatch(audit_stamp_matches(), error = function(e) NULL)
  if (!is.null(stamped)) {
    message("deploy gate: the audit passed on this exact tree at ", stamped, "; not run again.")
  } else {
    rs <- file.path(R.home("bin"), "Rscript")
    audit <- suppressWarnings(system2(rs, "scripts/audit.R", stdout = TRUE, stderr = TRUE))
    fails <- grep("Fail: *[1-9]", audit, value = TRUE)
    if (length(fails) || !any(grepl("AUDIT COMPLETE", audit, fixed = TRUE))) {
      cat(tail(audit, 25), sep = "\n")
      stop("deploy gate: the audit did not pass. Fix it, or set DEPLOY_SKIP_GATE=1 and record why.",
           call. = FALSE)
    }
  }
  status <- tryCatch(system2("git", c("status", "--porcelain"), stdout = TRUE, stderr = FALSE),
                     error = function(e) character(0))
  status <- status[nzchar(trimws(status))]
  # OneDrive re-stamps Office files with SharePoint metadata within a minute
  # of any checkout or build (the audit above takes longer than that), which
  # made the gate refuse three deploys on 2026-09-21 over www/user_guide.docx
  # whose document text had not changed. A modified .docx whose
  # word/document.xml equals the committed one is restored and not counted.
  docx_mod <- status[grepl("^ M .*[.]docx$", status)]
  for (line in docx_mod) {
    path <- trimws(sub("^ M ", "", line))
    same <- tryCatch({
      td <- tempfile(); dir.create(td)
      head_copy <- file.path(td, "head.docx")
      system2("git", c("show", shQuote(paste0("HEAD:", path))), stdout = head_copy, stderr = FALSE)
      a <- unzip(path, "word/document.xml", exdir = file.path(td, "a"))
      b <- unzip(head_copy, "word/document.xml", exdir = file.path(td, "b"))
      identical(readBin(a, "raw", file.size(a)), readBin(b, "raw", file.size(b)))
    }, error = function(e) FALSE)
    if (isTRUE(same)) {
      system2("git", c("checkout", "--", shQuote(path)), stdout = FALSE, stderr = FALSE)
      message("deploy gate: ", path, " differed only in OneDrive metadata; restored.")
      status <- setdiff(status, line)
    }
  }
  if (length(status)) {
    cat(status, sep = "\n")
    stop("deploy gate: the working tree is not clean; commit or stash first.", call. = FALSE)
  }
  message("deploy gate: audit clean, working tree clean.")
}

# 2026-11-13: deploy only when nobody is using the app. A deploy stops the
# running instance, so a user in the middle of a run loses it. shinyapps.io
# reports the open connections every 5 minutes (container_status /
# connect_count, a few minutes late); the app counts as free when the last
# 15 minutes show none. A tab left open counts as a user, including yours.
#   DEPLOY_WAIT_MINUTES=120  wait up to 120 minutes for the app to be free,
#                            checking every 5 minutes (default 0: stop now)
#   DEPLOY_IGNORE_USERS=1    deploy even when the app is in use
.app_users <- function() {
  m <- tryCatch(
    rsconnect::showMetrics("container_status", "connect_count",
                           appName = "cattle-ghg-uncertainty", account = "mlolita26",
                           server = "shinyapps.io", from = "20m", interval = "5m"),
    # 2026-11-16: shinyapps.io answers "No data." when the app has been asleep
    # for the whole window (no container running), which means no one is on it.
    error = function(e) if (grepl("No data", conditionMessage(e), fixed = TRUE))
      data.frame(time = Sys.time()[0], connect_count = numeric(0)) else stop(e))
  if (!nrow(m)) return(list(busy = FALSE, peak = 0, last = "no data, the app is asleep"))
  m <- m[order(m$time), , drop = FALSE]
  recent <- utils::tail(m, 3)
  list(busy = any(recent$connect_count > 0, na.rm = TRUE),
       peak = max(c(0, recent$connect_count), na.rm = TRUE),
       last = if (nrow(m)) format(max(m$time)) else "no data")
}
if (!identical(Sys.getenv("DEPLOY_IGNORE_USERS"), "1")) {
  wait_min <- suppressWarnings(as.numeric(Sys.getenv("DEPLOY_WAIT_MINUTES", "0")))
  if (!is.finite(wait_min)) wait_min <- 0
  t0 <- Sys.time()
  repeat {
    u <- tryCatch(.app_users(), error = function(e)
      stop("deploy gate: could not read the app's connections (", conditionMessage(e),
           "). Set DEPLOY_IGNORE_USERS=1 to deploy anyway.", call. = FALSE))
    if (!u$busy) {
      message("deploy gate: no one has used the app in the last 15 minutes (data to ", u$last, ", local time).")
      break
    }
    waited <- as.numeric(difftime(Sys.time(), t0, units = "mins"))
    if (waited >= wait_min)
      stop(sprintf(paste0("deploy gate: the app is in use (up to %.0f connection(s) in the last 15 minutes, ",
                          "data to %s, local time). Try later, set DEPLOY_WAIT_MINUTES to wait, or ",
                          "DEPLOY_IGNORE_USERS=1 to deploy anyway."), ceiling(u$peak), u$last), call. = FALSE)
    message(sprintf("deploy gate: the app is in use; checking again in 5 minutes (waited %.0f of %.0f).",
                    waited, wait_min))
    Sys.sleep(300)
  }
}

# Notify any newly-approved users (diff config/approved_users.csv against
# the local snapshot, send a SendGrid welcome to each new email). This
# runs BEFORE the deploy so the welcome arrives at the moment the user
# is approved, not after the deploy finishes. Best-effort: failures
# don't block the deploy.
tryCatch(source("scripts/notify_approved.R"),
         error = function(e) message("notify_approved skipped: ",
                                       conditionMessage(e)))

# 2026-10-28: an explicit file list. rsconnect 1.8 does not honour the
# .rscignore in this folder: every top-level folder was bundled, 341 MB,
# of which 306 MB were the workshop videos, uploaded on every deploy and
# once cut off by the network. The running app reads only what is listed
# here (R/, www/ incl. www/docs, defaults/, config/, translator_prompts/
# incl. its .manifest.json, app.R and the .Renviron with the secrets).
app_files <- c(
  "app.R", ".Renviron",
  # 2026-10-30: the VERSION file feeds the footer; it was missing from the
  # list, so the live footer showed no version.
  "VERSION",
  list.files("R", pattern = "[.]R$", full.names = TRUE),
  list.files("www", recursive = TRUE, full.names = TRUE),
  list.files("defaults", recursive = TRUE, full.names = TRUE),
  list.files("config", recursive = TRUE, full.names = TRUE),
  list.files("translator_prompts", recursive = TRUE, full.names = TRUE, all.files = TRUE)
)
app_files <- unique(app_files[file.exists(app_files) & !grepl("^www/docs/_cache/", app_files)])
message(sprintf("deploy: bundling %d files, %.1f MB", length(app_files),
                sum(file.size(app_files), na.rm = TRUE) / 1048576))

rsconnect::deployApp(
  appDir      = ".",
  appFiles    = app_files,
  appName     = "cattle-ghg-uncertainty",
  account     = "mlolita26",
  forceUpdate = TRUE,
  launch.browser = FALSE
  # 2026-06 note: shinyapps.io does NOT support the rsconnect `envVars`
  # argument (that's a Posit Connect feature). Instead, secrets are shipped
  # via a `.Renviron` file in the app root, which R reads on startup. The
  # file is gitignored (never enters git history) but is NOT in .rscignore
  # so it gets bundled into the deploy. Rotate keys by editing the local
  # .Renviron and re-deploying.
)

# 2026-12-09: record the R and package versions of this deploy in renv.lock,
# so that a copy built from the repository can restore the same environment.
# Commit renv.lock with the "Record deploy" commit.
tryCatch(source("scripts/write_lockfile.R", local = new.env()),
         error = function(e) message("write_lockfile skipped: ", conditionMessage(e)))
