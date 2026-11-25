# Usage: Rscript scripts/test_sensitivity_moved_values.R   (no API call, about 1 min)
#
# Trend mode (R/systems_builder.R, make_year_block_generator) finds the groups
# that share an estimate on the inventory-year values. In another year a group
# of that set whose value has moved gets its own marginal, still ordered by
# the shared latent: its draws have exactly the same ranks as the set's draw.
# The sensitivity regression then received two columns that move together,
# and split one effect between them: on a country case study (2026-11-25)
# "DE = 57.4 (5 groups)" came out at +0.177 and "DE (other cows)" at -0.174,
# a positive DE coefficient that has no physical meaning.
#
# This test builds that case: the Country X example copied under four region
# names, all four sharing their coefficients, then region_4's DE moved up by
# 3 points in year 2. It checks that the year-2 ranking holds no two columns
# of the same input with the same ranks, and that every DE coefficient is
# negative (a higher DE always lowers emissions).
suppressMessages({for (f in list.files("R", pattern = "[.]R$", full.names = TRUE)) source(f)})
ok <- function(cond, msg) { cat(if (isTRUE(cond)) "PASS" else "FAIL", msg, "\n"); if (!isTRUE(cond)) stop(msg) }

base  <- fill_bounds(generate_country_x_example())
specs <- do.call(rbind, lapply(paste0("region_", 1:4), function(r) { x <- base; x$aggregation_level <- r; x }))
n <- 2000L; s <- 42L

# year 2: region_4's DE moves up by 3 points, its range moves with it
y2 <- specs
mv <- y2$parameter == "DE" & y2$aggregation_level == "region_4"
ok(any(mv), "the example has DE rows for region_4")
y2$mean[mv]  <- y2$mean[mv]  + 3
y2$lower[mv] <- y2$lower[mv] + 3
y2$upper[mv] <- y2$upper[mv] + 3

gen    <- make_year_block_generator(specs, n, seed = s, rho = 1, crossgroup = "shared")
blocks <- gen(y2, 2L)
b   <- build_systems_data(y2, manure = NULL, n_iter = n, seed = .trend_year_seed(s, 2L),
                          crossgroup = "shared", pre_sampled_blocks = blocks)
sim <- run_inventory_simulation(b$systems, n_iter = n, gwp = "AR6", seed = .trend_year_seed(s, 2L))
res <- aggregate_sensitivity(sim$by_system, sim$inventory$total_co2e, method = "src")
src <- res$src
de  <- src[sub("\\s*[=(].*$", "", src$parameter) == "DE", c("parameter", "src", "groups")]
cat("\nDE rows of the year-2 ranking:\n"); print(de, row.names = FALSE); cat("\n")

ok(nrow(de) >= 1L, "DE appears in the ranking")
ok(all(de$src < 0), sprintf("every DE coefficient is negative (largest %+.3f)", max(de$src)))
# Before the fix: "DE (cows, region_4)" -0.685 and "DE = 55 (shared by 3
# groups)" -0.043, one effect split between two columns with the same ranks.
cows <- de[grepl("cows", de$groups, fixed = TRUE), , drop = FALSE]
ok(nrow(cows) == 1L, sprintf("the cows' DE of the four regions is one input (%d rows)", nrow(cows)))
ok(lengths(strsplit(cows$groups, "; ", fixed = TRUE)) == 4L, "that input covers the four regions")

ok(!any(duplicated(src$parameter)), "no input name appears twice in the ranking")
cat("TEST PASSED\n")
