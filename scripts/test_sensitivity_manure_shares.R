# Usage: Rscript scripts/test_sensitivity_manure_shares.R   (no API call, a few seconds)
#
# The manure shares of one group are rescaled to sum to exactly 1 in every
# draw, so the regression cannot tell them apart. Until 2026-11-25 it left
# one share out by itself and loaded its effect, with noise, onto the
# others: on a test inventory the dry-lot and pasture shares of one group
# ranked 2nd and 3rd (-0.62 and -0.61) although that group carries about 1 %
# of the variance. aggregate_sensitivity() and trend_sensitivity_delta() now
# leave out the largest share of each group (.drop_largest_share).
#
# Test case: one group, DE and three shares (pasture 55 %, dry lot 41 %,
# burned for fuel about 3 %). Emissions fall with DE and rise with the
# burned share only. Expected: no pasture row, a positive burned share, and
# a dry-lot share near zero. The old code gave pasture -0.48 and dry lot
# -0.47 and no row for the burned share.
suppressMessages({for (f in list.files("R", pattern = "[.]R$", full.names = TRUE)) source(f)})
ok <- function(cond, msg) { cat(if (isTRUE(cond)) "PASS" else "FAIL", msg, "\n"); if (!isTRUE(cond)) stop(msg) }

set.seed(1); n <- 4000L
x <- cbind(rbeta(n, 55, 45), rbeta(n, 41, 59), rbeta(n, 3, 97))
S <- x / rowSums(x)
samp <- data.frame(DE = rnorm(n, 55, 3), fraction_pasture = S[, 1],
                   fraction_dry_lot = S[, 2], fraction_burned_for_fuel = S[, 3])
y <- -10 * samp$DE + 400 * samp$fraction_burned_for_fuel + rnorm(n, 0, 5)
by_system <- list("non_dairy||emergent_beef||bulls" = list(samples = samp))

src <- aggregate_sensitivity(by_system, y, method = "src")$src
cat("\nRanking:\n"); print(src[, c("parameter", "src", "p_value")], row.names = FALSE); cat("\n")
base <- sub(" \\(.*$", "", src$parameter)    # "fraction_pasture (bulls)" -> "fraction_pasture"
get <- function(p) src$src[base == p]
ok(!"fraction_pasture" %in% base, "the largest share (pasture) is left out")
ok(length(get("fraction_burned_for_fuel")) == 1L && get("fraction_burned_for_fuel") > 0.05,
   sprintf("the burned share, the one that matters, is positive (%+.3f)", get("fraction_burned_for_fuel")))
ok(abs(get("fraction_dry_lot")) < 0.03, sprintf("the dry-lot share is near zero (%+.3f)", get("fraction_dry_lot")))
ok(get("DE") < -0.5, sprintf("DE keeps its effect (%+.3f)", get("DE")))

# shares that do not sum to a constant are left as they are
odd <- samp; odd$fraction_pasture <- odd$fraction_pasture * runif(n, 0.9, 1.1)
ok(identical(colnames(.drop_largest_share(odd)), colnames(odd)), "shares that do not sum to a constant are all kept")

# the change ranking applies the same rule to both years
res <- list(samples_by_year = list("2000" = by_system, "2010" = by_system),
            delta_total = list(per_iter = y - rev(y)), emission_sources = NULL)
d <- trend_sensitivity_delta(res, method = "src")$src
ok(!any(grepl("^fraction_pasture", d$parameter)), "the change ranking leaves the largest share out too")
cat("MANURE SHARES TEST PASSED\n")
