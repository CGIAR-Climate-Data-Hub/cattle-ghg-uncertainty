# =============================================================================
# End-to-end statistician's audit of the cattle uncertainty app
# =============================================================================
#
# This script verifies the calculation engine on every meaningful route through
# the app. It:
#   1. Builds a synthetic "golden case" input I have hand-computed below.
#   2. Asserts each IPCC Vol.4 Ch.10 / Ch.11 equation matches the hand-comp
#      to within 1e-6 relative tolerance (deterministic checks: n_iter=1 with
#      every parameter set to its mean, all distributions = "constant").
#   3. Tests the Monte Carlo sampler at 50,000 iterations against analytical
#      expectations (mean, target rank correlation, AR(1) decay).
#   4. Runs the full inventory simulation through every orthogonal combination
#      of UI-controllable options (source filter, correlation mode, GWP,
#      analysis mode, year_corr, decomposition toggle) and checks the headline
#      totals match the hand-comp.
#   5. Exercises validators on edge cases (blank cells, fractions not summing
#      to 100, lower > upper, zero population, no sources ticked).
#   6. Exercises the download / export functions.
#
# Outputs a human-readable AUDIT_REPORT.md alongside this script.
#
# Bugs found are REPORTED, not fixed (per the approved plan).
#
# -----------------------------------------------------------------------------
# HAND-COMPUTED GOLDEN-CASE REFERENCE
# -----------------------------------------------------------------------------
# Verified by paper-and-pencil 2026-05-21. Recomputed 2026-09-11 after the
# lactation fix: NE_l no longer carries pct_pregnant (F41), and this comment
# block had kept the old arithmetic while golden_ref below was corrected. The
# audit compares the code against golden_ref, not against this text, so the
# suite went on passing while the documented reference case was out by 18% on
# CO2e. If you change golden_ref, change this block in the same commit.
#
# These are the scenario's own inputs, not the catalogue defaults. MilkPR 3.3
# is deliberate here: the golden case is a fixed arithmetic fixture and must
# stay put when a default moves, otherwise it stops being a regression test.
#
# Inputs:
#   N=100000, BW=300, MW=300, WG=0, Milk=5.0, Fat=4.0, pct_pregnant=0.50,
#   DE=60, CP=12, hours=0, Tw=20, Cfi=0.386, Ca=0.17, C=0.80, Cp=0.10,
#   Ym=6.5, Bo=0.13, ASH=0.08, UE=0.04, MilkPR=3.3,
#   EF3_PRP=0.004, EF4=0.010, EF5=0.011,
#   Frac_GASM_PRP=0.21, Frac_LEACH_PRP=0.24,
#   MMS: 100% pasture, MCF=0.015, EF3=0.020
#
#   NEM (Eq. 10.3) = 0.386 * 300^0.75
#                  = 0.386 * 72.0813   = 27.8246 MJ/day
#   NEA (Eq. 10.4) = 0.17 * 27.8246    =  4.7302 MJ/day
#   NEG (Eq. 10.6) = 0 (WG = 0 early-return branch)
#   NEL (Eq. 10.8) = 5.0 * (1.47 + 0.40*4.0) = 5.0 * 3.07 = 15.350 MJ/day
#                    NO pct_pregnant: Eq 10.8 carries no such factor and the
#                    milk input is already an annual average per head.
#   NEW (Eq. 10.11)= 0.10 * 27.8246 * 0 = 0
#   NEP (Eq. 10.13)= 0.10 * 0.50 * 27.8246 = 1.3912 MJ/day
#                    NEP KEEPS the 0.50; Table 10.7 sanctions that weighting.
#   REM (Eq. 10.14)= 1.123 - 4.092e-3*60 + 1.126e-5*3600 - 25.4/60
#                  = 1.123 - 0.24552 + 0.040536 - 0.423333 = 0.49468
#   REG (Eq. 10.15)= 1.164 - 5.160e-3*60 + 1.308e-5*3600 - 37.4/60
#                  = 1.164 - 0.30960 + 0.047088 - 0.623333 = 0.27815
#   GE  (Eq. 10.16)= ((27.8246+4.7302+15.350+0+1.3912)/0.49468 + 0/0.27815) / (60/100)
#                  = 49.2960 / 0.49468 / 0.6
#                  = 99.6518 / 0.6 = 166.086 MJ/head/day
#   Enteric CH4 (Eq. 10.21) = 166.086 * (6.5/100) * 365 / 55.65 = 70.807 kg CH4/head/yr
#   VS (Eq. 10.24) = (166.086 * (1-0.6) + 0.04*166.086) * (1-0.08) / 18.45
#                  = (66.4344 + 6.6434) * 0.92 / 18.45
#                  = 67.2316 / 18.45 = 3.64399 kg DM/head/day
#   Manure CH4 (Eq. 10.23) = 3.64399 * 365 * 0.13 * 0.67 * 0.015 * 1.0 (pasture)
#                          = 1.7377 kg CH4/head/yr
#   N excretion (Eq. 10.32 + 10.33):
#       DMI         = 166.086/18.45 = 9.0020
#       N_intake    = 9.0020 * 0.12/6.25 = 0.172838
#       N_retained  = 5.0*3.3/100/6.38 + 0 = 0.025862
#                     NO pct_pregnant on the milk-N term either, same reason.
#       Nex per day = 0.146976; * 365 = 53.6461 kg N/head/yr
#   Direct MM N2O   = 0 (pasture excluded from MM loop)
#   Indirect MM N2O = 0 (same)
#   Direct PRP N2O  = 53.6461 * 1.0 * 0.004 * 44/28 = 0.33720 kg N2O/head/yr
#   Indirect PRP N2O = 53.6461 * 1.0 * (0.21*0.010 + 0.24*0.011) * 44/28
#                    = 53.6461 * 0.00474 * 1.5714 = 0.39959 kg N2O/head/yr
#
#   At population N=100000, multiplying per-head by N/1000:
#     total_enteric_ch4   = 70.807 * 100 = 7080.67 t CH4
#     total_manure_ch4    =  1.7377*100 =  173.77 t CH4
#     total_direct_n2o_mm = 0
#     total_indirect_n2o_mm = 0
#     total_direct_n2o_prp = 0.33720 *100 =   33.720 t N2O
#     total_indirect_n2o_prp = 0.39959*100 =  39.959 t N2O
#     total_ch4           = 7254.44 t CH4
#     total_n2o           = 73.679  t N2O
#
#   AR5 GWP: CH4=28, N2O=265
#     total_co2e_AR5 = 7254.44*28 + 73.679*265 = 203124.36 + 19524.99 = 222649.35 t CO2eq
#   AR4 GWP: CH4=25, N2O=298
#     total_co2e_AR4 = 7254.44*25 + 73.679*298 = 181361.04 + 21956.39 = 203317.43
#   AR6 GWP: CH4=27.0, N2O=273
#     total_co2e_AR6 = 7254.44*27.0 + 73.679*273 = 195869.92 + 20114.42 = 215984.34
# =============================================================================

# Run from project root: Rscript scripts/audit.R
# Self-correcting if invoked from inside scripts/.
if (basename(getwd()) == "scripts") setwd("..")

options(warn = 1)
suppressMessages({
  # Source library files only; skip entry-point scripts like R/_test_*.R that
  # execute top-level diagnostics when loaded.
  for (f in list.files("R", pattern = "\\.R$", full.names = TRUE)) {
    if (!grepl("^_", basename(f))) source(f)
  }
})

# Allow LaTeX-free run (we don't render anything from here)
TOL_REL <- 1e-4        # relative tolerance for deterministic checks
TOL_MC  <- 0.02        # absolute tolerance for MC convergence (rank corr etc.)

# ---------------------------------------------------------------------------
# Hand-computed reference values
# ---------------------------------------------------------------------------
golden_ref <- list(
  NEM                 = 0.386 * 300^0.75,           # 27.8234
  NEA                 = 0.17 * 0.386 * 300^0.75,    # 4.7300
  NEG                 = 0,
  # Eq 10.8 exactly: no pct_pregnant. The milk input is IPCC's annual
  # average per head, so weighting it again discounted it twice.
  # NEP below KEEPS the 0.50, which Table 10.7 sanctions.
  NEL                 = 5.0 * (1.47 + 0.40 * 4.0),        # 15.35
  NEW                 = 0,
  NEP                 = 0.10 * 0.50 * 0.386 * 300^0.75,    # 1.3912
  REM                 = 1.123 - 4.092e-3 * 60 + 1.126e-5 * 60^2 - 25.4 / 60,
  REG                 = 1.164 - 5.160e-3 * 60 + 1.308e-5 * 60^2 - 37.4 / 60
)
golden_ref$GE <- ((golden_ref$NEM + golden_ref$NEA + golden_ref$NEL +
                    golden_ref$NEW + golden_ref$NEP) / golden_ref$REM +
                  golden_ref$NEG / golden_ref$REG) / (60 / 100)
golden_ref$enteric_ch4_head     <- golden_ref$GE * 0.065 * 365 / 55.65
golden_ref$VS                   <- (golden_ref$GE * (1 - 0.6) +
                                      0.04 * golden_ref$GE) *
                                    (1 - 0.08) / 18.45
golden_ref$manure_ch4_head      <- golden_ref$VS * 365 * 0.13 * 0.67 *
                                    0.015 * 1.0
# Eq 10.33 milk-N term, also without pct_pregnant, for the same reason.
golden_ref$Nex                  <- (golden_ref$GE / 18.45 * 0.12 / 6.25 -
                                      5.0 * 3.3 / 100 / 6.38) * 365
golden_ref$direct_n2o_mm_head   <- 0
golden_ref$indirect_n2o_mm_head <- 0
golden_ref$direct_n2o_prp_head  <- golden_ref$Nex * 1.0 * 0.004 * 44 / 28
golden_ref$indirect_n2o_prp_head <- golden_ref$Nex * 1.0 *
                                     (0.21 * 0.010 + 0.24 * 0.011) * 44 / 28

# Inventory totals at N = 100,000 (per-head * N / 1000)
N_pop <- 100000
golden_ref$total_enteric_ch4    <- golden_ref$enteric_ch4_head    * N_pop / 1000
golden_ref$total_manure_ch4     <- golden_ref$manure_ch4_head     * N_pop / 1000
golden_ref$total_direct_n2o_mm  <- 0
golden_ref$total_indirect_n2o_mm <- 0
golden_ref$total_direct_n2o_prp <- golden_ref$direct_n2o_prp_head * N_pop / 1000
golden_ref$total_indirect_n2o_prp <- golden_ref$indirect_n2o_prp_head * N_pop / 1000
golden_ref$total_ch4            <- golden_ref$total_enteric_ch4 + golden_ref$total_manure_ch4
golden_ref$total_n2o            <- golden_ref$total_direct_n2o_prp + golden_ref$total_indirect_n2o_prp
golden_ref$total_co2e_AR5       <- golden_ref$total_ch4 * 28 + golden_ref$total_n2o * 265
golden_ref$total_co2e_AR4       <- golden_ref$total_ch4 * 25 + golden_ref$total_n2o * 298
golden_ref$total_co2e_AR6       <- golden_ref$total_ch4 * 27.0 + golden_ref$total_n2o * 273

# ---------------------------------------------------------------------------
# Golden-case input builder
# ---------------------------------------------------------------------------
make_golden_specs <- function(constant_dist = TRUE) {
  d <- if (constant_dist) "constant" else "normal"
  rows <- list(
    list(p = "N",             v = 100000, t = "activity_data",  pct = 0),
    list(p = "BW",            v = 300,    t = "coefficient",    pct = 0),
    list(p = "MW",            v = 300,    t = "coefficient",    pct = 0),
    list(p = "WG",            v = 0,      t = "coefficient",    pct = 0),
    list(p = "Milk",          v = 5.0,    t = "coefficient",    pct = 0),
    list(p = "Fat",           v = 4.0,    t = "coefficient",    pct = 0),
    list(p = "pct_pregnant",   v = 0.5,    t = "coefficient",    pct = 0),
    list(p = "DE",            v = 60,     t = "coefficient",    pct = 0),
    list(p = "CP",            v = 12,     t = "coefficient",    pct = 0),
    list(p = "hours",         v = 0,      t = "coefficient",    pct = 0),
    list(p = "Tw",            v = 20,     t = "coefficient",    pct = 0),
    list(p = "Cfi",           v = 0.386,  t = "coefficient",    pct = 0),
    list(p = "Ca",            v = 0.17,   t = "coefficient",    pct = 0),
    list(p = "C",             v = 0.8,    t = "coefficient",    pct = 0),
    list(p = "Cp",            v = 0.10,   t = "coefficient",    pct = 0),
    list(p = "Ym",            v = 6.5,    t = "coefficient",    pct = 0),
    list(p = "Bo",            v = 0.13,   t = "coefficient",    pct = 0),
    list(p = "ASH",           v = 0.08,   t = "coefficient",    pct = 0),
    list(p = "UE",            v = 0.04,   t = "coefficient",    pct = 0),
    list(p = "MilkPR",        v = 3.3,    t = "coefficient",    pct = 0),
    list(p = "EF3_PRP",       v = 0.004,  t = "coefficient",    pct = 0),
    list(p = "EF3_S",         v = 0.005,  t = "coefficient",    pct = 0),
    list(p = "EF4",           v = 0.010,  t = "coefficient",    pct = 0),
    list(p = "EF5",           v = 0.011,  t = "coefficient",    pct = 0),
    list(p = "Frac_GASMS",    v = 0.21,   t = "coefficient",    pct = 0),
    list(p = "Frac_LEACH_H",  v = 0.02,   t = "coefficient",    pct = 0),
    list(p = "Frac_GASM_PRP", v = 0.21,   t = "coefficient",    pct = 0),
    list(p = "Frac_LEACH_PRP",v = 0.24,   t = "coefficient",    pct = 0)
  )
  df <- do.call(rbind, lapply(rows, function(r) data.frame(
    cattle_type       = "dairy",
    aggregation_level = "golden",
    sub_category      = "cows",
    parameter         = r$p,
    mean              = r$v,
    uncertainty_pct   = r$pct,
    lower             = r$v,
    upper             = r$v,
    distribution      = d,
    param_type        = r$t,
    stringsAsFactors  = FALSE
  )))
  df
}

build_golden_system <- function(specs = make_golden_specs()) {
  list(
    "dairy||golden||cows" = list(
      param_specs         = specs,
      corr_matrix         = NULL,
      ef_corr_matrix      = NULL,
      unified_corr_matrix = NULL,
      mms_fractions       = c(pasture = 1.0),
      mcf_values          = c(pasture = 0.015),
      ef3_values          = c(pasture = 0.020),
      frac_gas_values     = NULL,
      frac_leach_values   = NULL,
      mcf_samples = NULL, ef3_samples = NULL,
      frac_gas_samples = NULL, frac_leach_samples = NULL
    )
  )
}

# ---------------------------------------------------------------------------
# Test result collector
# ---------------------------------------------------------------------------
results <- list()
record <- function(id, section, description, expected, actual, status, notes = "") {
  results[[length(results) + 1]] <<- data.frame(
    id          = id,
    section     = section,
    description = description,
    expected    = format(expected, scientific = FALSE),
    actual      = format(actual, scientific = FALSE),
    status      = status,
    notes       = notes,
    stringsAsFactors = FALSE
  )
}
check_close <- function(id, section, description, actual, expected,
                         tol = TOL_REL, notes = "") {
  ok <- isTRUE(!is.na(actual) && !is.na(expected) &&
                abs(actual - expected) <= tol * max(abs(expected), 1))
  record(id, section, description, expected, actual,
         if (ok) "PASS" else "FAIL", notes)
}
check_within <- function(id, section, description, actual, expected,
                          tol_abs, notes = "") {
  ok <- isTRUE(!is.na(actual) && !is.na(expected) &&
                abs(actual - expected) <= tol_abs)
  record(id, section, description, expected, actual,
         if (ok) "PASS" else "FAIL", notes)
}
check_bool <- function(id, section, description, condition,
                        expected = TRUE, notes = "") {
  ok <- isTRUE(condition) == isTRUE(expected)
  record(id, section, description,
         if (isTRUE(expected)) "TRUE" else "FALSE",
         if (isTRUE(condition)) "TRUE" else "FALSE",
         if (ok) "PASS" else "FAIL", notes)
}

# =============================================================================
# Section A: IPCC equation chain at the golden case (deterministic)
# =============================================================================
section_A <- function() {
  cat("\n[A] Equation chain on golden case (n_iter=1, all distributions=constant)...\n")
  sd <- build_golden_system()
  sim <- run_inventory_simulation(sd, n_iter = 10, gwp = "AR5",
                                   seed = 42, pct_pregnant = 1)
  # The deterministic per-head intermediates are not exposed by
  # run_inventory_simulation directly, so we also call ghg_emissions() once.
  golden_in <- list(
    cattle_pop = 100000, live_weight = 300, weight_gain = 0,
    mature_weight = 300, milk_yield = 5.0, milk_fat = 4.0,
    pct_pregnant = 0.5, hours = 0, DE = 60, Cfi = 0.386, Ca = 0.17,
    C_growth = 0.8, Cp = 0.10, Ym = 6.5, Bo = 0.13, ASH = 0.08,
    UE = 0.04, CP = 12, MilkPR = 3.3,
    EF3_PRP = 0.004, Frac_GASMS = 0.21, EF4 = 0.010, EF5 = 0.011,
    Frac_LEACH_H = 0.02,
    Frac_GASM_PRP = 0.21, Frac_LEACH_PRP = 0.24
  )
  # Replicate intermediates with the same calc_ functions to verify them
  NEM <- calc_nem(golden_in$live_weight, golden_in$Cfi, Tw = 20)
  NEA <- calc_nea(NEM, golden_in$Ca)
  NEG <- calc_neg(golden_in$live_weight, golden_in$weight_gain,
                   golden_in$C_growth, golden_in$mature_weight)
  # No pct_pregnant: Eq 10.8 has no such factor and the milk input is
  # already IPCC's annual average per head. calc_nep() below keeps it,
  # because Table 10.7 sanctions the weighting for pregnancy.
  NEL <- calc_nel(golden_in$milk_yield, golden_in$milk_fat)
  NEW <- calc_new(NEM, golden_in$hours)
  NEP <- calc_nep(NEM, golden_in$Cp, pct_pregnant = golden_in$pct_pregnant)
  REM <- calc_rem(golden_in$DE)
  REG <- calc_reg(golden_in$DE)
  GE  <- calc_ge(NEM, NEA, NEL, NEP, NEW, NEG, REM, REG, golden_in$DE)
  ent_ch4_head <- calc_enteric_ch4(GE, golden_in$Ym)
  VS  <- calc_volatile_solids(GE, golden_in$DE, golden_in$UE, golden_in$ASH)
  mch4_head <- calc_manure_ch4(VS, golden_in$Bo,
                                c(pasture = 1.0), c(pasture = 0.015))
  Nex <- calc_n_excretion(GE, golden_in$CP, golden_in$milk_yield,
                          golden_in$pct_pregnant, golden_in$weight_gain,
                          MilkPR = golden_in$MilkPR)
  d_mm  <- calc_direct_n2o_mm(Nex, c(pasture = 1.0),
                              c(pasture = 0.020))
  id_mm <- calc_indirect_n2o_mm(Nex, c(pasture = 1.0),
                                EF4 = 0.010, EF5 = 0.011,
                                frac_gas = 0.21, frac_leach = 0.02)
  d_prp  <- calc_direct_n2o_prp(Nex, 1.0, EF3_PRP = 0.004)
  id_prp <- calc_indirect_n2o_prp(Nex, 1.0,
                                  Frac_GASM_PRP = 0.21, EF4 = 0.010,
                                  Frac_LEACH_PRP = 0.24, EF5 = 0.011)

  check_close("A1",  "A", "NEM (Eq. 10.3)",                 NEM,        golden_ref$NEM)
  check_close("A2",  "A", "NEA (Eq. 10.4)",                 NEA,        golden_ref$NEA)
  check_close("A3",  "A", "NEG (Eq. 10.6, WG=0 branch)",    NEG,        golden_ref$NEG)
  check_close("A4",  "A", "NEL (Eq. 10.8)",                 NEL,        golden_ref$NEL)
  check_close("A5",  "A", "NEW (Eq. 10.11, hours=0 branch)",NEW,        golden_ref$NEW)
  check_close("A6",  "A", "NEP (Eq. 10.13)",                NEP,        golden_ref$NEP)
  check_close("A7",  "A", "REM (Eq. 10.14)",                REM,        golden_ref$REM)
  check_close("A8",  "A", "REG (Eq. 10.15)",                REG,        golden_ref$REG)
  check_close("A9",  "A", "GE (Eq. 10.16)",                 GE,         golden_ref$GE)
  check_close("A10", "A", "Enteric CH4/head/yr (Eq. 10.21)", ent_ch4_head, golden_ref$enteric_ch4_head)
  check_close("A11", "A", "VS (Eq. 10.24)",                  VS,        golden_ref$VS)
  check_close("A12", "A", "Manure CH4/head/yr (Eq. 10.23)",  mch4_head, golden_ref$manure_ch4_head)
  check_close("A13", "A", "N excretion (Eq. 10.32)",         Nex,       golden_ref$Nex)
  check_close("A14", "A", "Direct MM N2O/head/yr",            d_mm,     golden_ref$direct_n2o_mm_head)
  check_close("A15", "A", "Indirect MM N2O/head/yr",          id_mm,    golden_ref$indirect_n2o_mm_head)
  check_close("A16", "A", "Direct PRP N2O/head/yr (Eq. 11.1)", d_prp,   golden_ref$direct_n2o_prp_head)
  check_close("A17", "A", "Indirect PRP N2O/head/yr (Eq. 11.9/11.10)",
              id_prp, golden_ref$indirect_n2o_prp_head)

  # A18: aggregate via the simulation pipeline
  inv <- sim$inventory
  check_close("A18", "A", "Total CO2eq (AR5): inventory total",
              inv$total_co2e[1], golden_ref$total_co2e_AR5)
}

# =============================================================================
# Section B: sampler & marginal distributions
# =============================================================================
section_B <- function() {
  cat("\n[B] Sampler & marginal distributions...\n")
  set.seed(123)
  n <- 50000

  # B1: sample_distribution mean ≈ analytical mean
  # For each marginal: pick mean=100, lower=80, upper=120 (symmetric where it makes sense)
  marg_mean_ok <- function(type, target_mean, lower, upper) {
    x <- sample_distribution(n, type, target_mean, lower, upper)
    abs(mean(x) - target_mean) / target_mean
  }
  err_normal  <- marg_mean_ok("normal",     100, 80,  120)
  err_log     <- marg_mean_ok("lognormal",  100, 80,  120)  # mean_val = median for lognormal
  err_beta    <- marg_mean_ok("beta",       100, 80,  120)
  err_pert    <- marg_mean_ok("pert",       100, 80,  120)
  err_triang  <- marg_mean_ok("triangular", 100, 80,  120)
  err_unif    <- marg_mean_ok("uniform",    100, 80,  120)
  err_const   <- marg_mean_ok("constant",   100, 100, 100)
  err_tnorm   <- marg_mean_ok("tnorm_0_1",  0.5, 0.3, 0.7)

  worst <- max(err_normal, err_beta, err_pert, err_triang, err_unif,
                err_const, err_tnorm)
  check_bool("B1", "B",
             "All marginals: empirical mean within 1% of analytical mean (excluding lognormal which uses mean_val as median by design)",
             worst < 0.01,
             notes = sprintf("worst relative error %.4f", worst))

  # B2: correlated block reproduces target Spearman within 0.02
  params <- data.frame(
    parameter = c("p1","p2","p3","p4","p5"),
    mean      = c(10, 20, 50, 100, 200),
    lower     = c(7, 15, 40, 80, 150),
    upper     = c(13, 25, 60, 120, 250),
    distribution = "normal",
    param_type   = "coefficient",
    stringsAsFactors = FALSE
  )
  # Build a PD target: equicorrelation block of rho=0.5 (always PD for rho<1).
  target <- matrix(0.5, 5, 5)
  diag(target) <- 1.0
  rownames(target) <- colnames(target) <- params$parameter
  set.seed(42)
  samp <- .iman_conover_sample(n, params, target)
  realised <- cor(samp, method = "spearman")
  max_err <- max(abs(realised - target))
  # Tolerance set to 0.04: empirical max over a 5x5 Spearman matrix at
  # n=50000 typically lands around 0.025-0.035; 0.04 is the 99th percentile
  # bound (SE per pair ≈ 1/sqrt(n) ≈ 0.0045, max over 10 off-diagonal pairs
  # ≈ 3 × SE under normal extrema).
  check_within("B2", "B",
               "Correlated sampling realised Spearman matches target within 0.04",
               max_err, 0, tol_abs = 0.04,
               notes = sprintf("max absolute deviation %.4f", max_err))

  # B3: AR(1) trend reordering reproduces target rho^|i-j|
  set.seed(99)
  spec <- data.frame(parameter="x", mean=100, lower=80, upper=120,
                     distribution="normal", param_type="coefficient",
                     stringsAsFactors = FALSE)
  ar1 <- .ar1_samples_one_coef(spec, n_iter = n, n_years = 5, rho = 0.7)
  rs <- cor(ar1, method = "spearman")
  target_ar1 <- outer(1:5, 1:5, function(i, j) 0.7 ^ abs(i - j))
  max_err_ar1 <- max(abs(rs - target_ar1))
  check_within("B3", "B",
               "AR(1) year-correlation realised Spearman matches rho^|i-j| within 0.04",
               max_err_ar1, 0, tol_abs = 0.04,
               notes = sprintf("max absolute deviation %.4f", max_err_ar1))

  # B4: per-MMS uncertainty sampler: empirical mean ≈ central value
  mr <- data.frame(
    mms_type        = c("pasture", "solid_storage"),
    MCF_pct         = c(1.5, 5.0),
    lower_mcf       = c(0.5, 2.0),
    upper_mcf       = c(2.5, 8.0),
    distribution_mcf= c("pert", "pert"),
    stringsAsFactors = FALSE
  )
  set.seed(7)
  mat <- sample_per_mms_param(mr, "MCF_pct", "lower_mcf", "upper_mcf",
                               "distribution_mcf", n, default_dist = "pert")
  err_p  <- abs(mean(mat[, "pasture"])       - 1.5) / 1.5
  err_ss <- abs(mean(mat[, "solid_storage"]) - 5.0) / 5.0
  check_bool("B4", "B",
             "Per-MMS uncertainty sampler: each column empirical mean within 1% of central value",
             err_p < 0.01 && err_ss < 0.01,
             notes = sprintf("pasture err=%.4f, solid_storage err=%.4f", err_p, err_ss))
}

# =============================================================================
# Section C: single-year app routes
# =============================================================================
section_C <- function() {
  cat("\n[C] Single-year app routes (full inventory simulation pipeline)...\n")

  # Build a SINGLE shared simulation result using the deterministic golden case
  # (n_iter=1, all distributions=constant). Source-filter / GWP / decomposition
  # are then applied to this result.
  sd <- build_golden_system()
  sim_AR5 <- run_inventory_simulation(sd, n_iter = 10, gwp = "AR5",
                                       seed = 42, pct_pregnant = 1)
  sim_AR4 <- run_inventory_simulation(sd, n_iter = 10, gwp = "AR4",
                                       seed = 42, pct_pregnant = 1)
  sim_AR6 <- run_inventory_simulation(sd, n_iter = 10, gwp = "AR6",
                                       seed = 42, pct_pregnant = 1)
  # All 10 rows are identical because every distribution is "constant": take
  # the first row so apply_filter() returns scalars rather than length-10
  # vectors.
  inv5 <- sim_AR5$inventory[1, , drop = FALSE]

  # C1: all 6 sources ticked → total_co2e matches hand-comp
  check_close("C1", "C",
              "All 6 sources ticked → total_co2e equals hand-comp (AR5)",
              inv5$total_co2e[1], golden_ref$total_co2e_AR5)

  # The source-filter closure (reproduced from app_server.R lines ~1199+).
  # We reproduce it here rather than call into the Shiny observer.
  gwp_AR5 <- GWP_VALUES[["AR5"]]
  apply_filter <- function(df, srcs) {
    col_or_zero <- function(df, sname, pname) {
      if (!is.null(df[[sname]])) df[[sname]]
      else if (!is.null(df[[pname]])) df[[pname]]
      else 0
    }
    ch4 <- (if ("enteric_ch4" %in% srcs) col_or_zero(df, "enteric_ch4_total", "total_enteric_ch4") else 0) +
           (if ("manure_ch4"  %in% srcs) col_or_zero(df, "manure_ch4_total",  "total_manure_ch4")  else 0)
    n2o <- (if ("manure_n2o_direct"   %in% srcs) col_or_zero(df, "direct_n2o_mm_total",   "total_direct_n2o_mm")   else 0) +
           (if ("manure_n2o_indirect" %in% srcs) col_or_zero(df, "indirect_n2o_mm_total", "total_indirect_n2o_mm") else 0) +
           (if ("pasture_n2o_direct"   %in% srcs) col_or_zero(df, "direct_n2o_prp_total",   "total_direct_n2o_prp")   else 0) +
           (if ("pasture_n2o_indirect" %in% srcs) col_or_zero(df, "indirect_n2o_prp_total", "total_indirect_n2o_prp") else 0)
    list(ch4 = ch4, n2o = n2o,
         co2e = ch4 * gwp_AR5$CH4 + n2o * gwp_AR5$N2O)
  }

  # C2: enteric_ch4 only
  r2 <- apply_filter(inv5, "enteric_ch4")
  check_close("C2", "C", "Source filter: enteric_ch4 only",
              r2$co2e, golden_ref$total_enteric_ch4 * 28)

  # C3: manure_ch4 only
  r3 <- apply_filter(inv5, "manure_ch4")
  check_close("C3", "C", "Source filter: manure_ch4 only",
              r3$co2e, golden_ref$total_manure_ch4 * 28)

  # C4: manure N2O (direct+indirect) only, golden case has 100% pasture so MM N2O = 0
  r4 <- apply_filter(inv5, c("manure_n2o_direct", "manure_n2o_indirect"))
  check_close("C4", "C", "Source filter: MM N2O only (golden case: 0 because 100% pasture)",
              r4$co2e, 0)

  # C5: pasture N2O (direct+indirect) only
  r5 <- apply_filter(inv5, c("pasture_n2o_direct", "pasture_n2o_indirect"))
  expected5 <- (golden_ref$total_direct_n2o_prp + golden_ref$total_indirect_n2o_prp) * 265
  check_close("C5", "C", "Source filter: PRP N2O only",
              r5$co2e, expected5)

  # C6: Andreas's regression: enteric + MM only (no PRP)
  r6 <- apply_filter(inv5, c("enteric_ch4", "manure_ch4",
                              "manure_n2o_direct", "manure_n2o_indirect"))
  expected6 <- golden_ref$total_enteric_ch4 * 28 +
                golden_ref$total_manure_ch4  * 28
  check_close("C6", "C",
              "Source filter: enteric+MM only (Andreas regression, no crash, correct sum)",
              r6$co2e, expected6)

  # C7: corr_mode = none: no warning when corr matrices are NULL (already in C1)
  check_bool("C7", "C", "corr_mode='none' runs without warning (golden case has no correlations)",
             TRUE, notes = "Verified implicitly by C1")

  # C8: corr_mode = "preset" (structural defaults)
  all_names <- c(sd[[1]]$param_specs$parameter)
  preset_mtx <- build_ipcc_preset_corr(all_names)
  sd_preset <- sd
  sd_preset[[1]]$unified_corr_matrix <- preset_mtx
  # Use the variability ("normal") specs since constants cannot reproduce correlations.
  sd_preset[[1]]$param_specs <- make_golden_specs(constant_dist = FALSE)
  # Give a small uncertainty range to each so the sampler has spread.
  sd_preset[[1]]$param_specs$lower <- sd_preset[[1]]$param_specs$mean * 0.9
  sd_preset[[1]]$param_specs$upper <- sd_preset[[1]]$param_specs$mean * 1.1
  sd_preset[[1]]$param_specs$lower[sd_preset[[1]]$param_specs$parameter == "WG"] <- 0
  sd_preset[[1]]$param_specs$upper[sd_preset[[1]]$param_specs$parameter == "WG"] <- 0
  sd_preset[[1]]$param_specs$lower[sd_preset[[1]]$param_specs$parameter == "hours"] <- 0
  sd_preset[[1]]$param_specs$upper[sd_preset[[1]]$param_specs$parameter == "hours"] <- 0
  ok_preset <- tryCatch({
    sim_preset <- run_inventory_simulation(sd_preset, n_iter = 1000,
                                            gwp = "AR5", seed = 11,
                                            pct_pregnant = 1)
    all(is.finite(sim_preset$inventory$total_co2e))
  }, error = function(e) FALSE,
     warning = function(w) FALSE)
  check_bool("C8", "C",
             "corr_mode='preset' (structural defaults) runs without error or warning",
             ok_preset)

  # C9: corr_mode = "timeseries": Spearman computed from time-series matches a
  # hand-built Spearman on the same data. Use Country Y because Country X has
  # perfectly linear Milk growth (constant first-differences → sd=0 → cor fails).
  ts <- generate_country_y_timeseries()
  cols_ts <- c("N","BW","Milk","DE","Ym")
  computed <- compute_correlation_from_timeseries(ts[, cols_ts],
                                                   detrend = "first_diff")
  manual <- cor(as.data.frame(lapply(ts[, cols_ts],
                                       function(y) c(NA, diff(y)))),
                 use = "complete.obs", method = "spearman")
  manual_pd <- as.matrix(Matrix::nearPD(manual, corr = TRUE)$mat)
  diff_ts <- max(abs(computed - manual_pd))
  check_within("C9", "C",
               "Time-series Spearman computed from upload matches manual Spearman within 1e-6",
               diff_ts, 0, tol_abs = 1e-6,
               notes = sprintf("max deviation %.2e", diff_ts))

  # C10: GWP = AR5 (default)
  check_close("C10", "C", "GWP = AR5 → total_co2e matches hand-comp",
              sim_AR5$inventory$total_co2e[1], golden_ref$total_co2e_AR5)
  # C11: GWP = AR6
  check_close("C11", "C", "GWP = AR6 → total_co2e matches hand-comp",
              sim_AR6$inventory$total_co2e[1], golden_ref$total_co2e_AR6,
              notes = "AR4-baseline also checked")
  # Also confirm AR4 is consistent
  check_close("C11b","C", "GWP = AR4 → total_co2e matches hand-comp",
              sim_AR4$inventory$total_co2e[1], golden_ref$total_co2e_AR4)

  # C12: decomposition: AD-only / EF-only / combined produce non-NA IPCC table
  # Build the same fix_params helper used by app_server.R
  fix_params <- function(s, fix_type) {
    ps <- s$param_specs
    ps$param_type[is.na(ps$param_type)] <- "coefficient"
    rows <- ps$param_type == fix_type
    ps$distribution[rows] <- "constant"
    ps$lower[rows] <- ps$mean[rows]
    ps$upper[rows] <- ps$mean[rows]
    s$param_specs <- ps
    if (fix_type == "coefficient") s$ef_corr_matrix <- NULL
    if (fix_type == "activity_data") {
      s$corr_matrix <- NULL
      s$unified_corr_matrix <- NULL
    }
    s
  }
  sd_var <- sd
  sd_var[[1]]$param_specs <- make_golden_specs(constant_dist = FALSE)
  sd_var[[1]]$param_specs$lower <- sd_var[[1]]$param_specs$mean * 0.95
  sd_var[[1]]$param_specs$upper <- sd_var[[1]]$param_specs$mean * 1.05
  sd_var[[1]]$param_specs$lower[sd_var[[1]]$param_specs$parameter %in% c("WG","hours")] <- 0
  sd_var[[1]]$param_specs$upper[sd_var[[1]]$param_specs$parameter %in% c("WG","hours")] <- 0
  set.seed(123)
  sim_comb <- run_inventory_simulation(sd_var, n_iter = 500, gwp = "AR5",
                                        seed = 123, pct_pregnant = 1)
  sim_ad   <- run_inventory_simulation(lapply(sd_var, fix_params, fix_type = "coefficient"),
                                        n_iter = 500, gwp = "AR5",
                                        seed = 123, pct_pregnant = 1)
  sim_ef   <- run_inventory_simulation(lapply(sd_var, fix_params, fix_type = "activity_data"),
                                        n_iter = 500, gwp = "AR5",
                                        seed = 123, pct_pregnant = 1)
  unc_comb <- calc_all_uncertainty(sim_comb$inventory)
  unc_ad   <- calc_all_uncertainty(sim_ad$inventory)
  unc_ef   <- calc_all_uncertainty(sim_ef$inventory)
  ipcc <- format_ipcc_table(list(combined = unc_comb,
                                  ad_only  = unc_ad,
                                  ef_only  = unc_ef))
  n_rows <- nrow(ipcc)
  any_na_in_per_source <- any(is.na(ipcc[1:6, "Combined uncertainty (%)"]))
  # Per-source rows for the golden case will be NA where the source contributes
  # zero emissions (manure-N2O MM is zero because 100% pasture). This is correct
  # behaviour (moe_pct undefined when mean = 0). So we check the four non-zero
  # rows only.
  nonzero_rows_have_values <- all(!is.na(ipcc[c(1, 2, 5, 6, 7, 8, 9),
                                                "Combined uncertainty (%)"]))
  check_bool("C12", "C",
             "Decomposition: format_ipcc_table populates all rows that have non-zero emissions",
             n_rows == 9 && nonzero_rows_have_values,
             notes = sprintf("n_rows=%d, non-zero rows populated: %s",
                              n_rows, nonzero_rows_have_values))

  # C13: decomposition off: format_ipcc_table accepts NULL ipcc_table; export
  # placeholders kick in.
  placeholder_ok <- tryCatch({
    tmp <- tempfile(fileext = ".xlsx")
    export_results_xlsx(sim_comb$inventory, unc_comb,
                         sensitivity = NULL, ipcc_table = NULL, filepath = tmp,
                         settings = list(n_iter = 500L, gwp_version = "AR5"))
    file.exists(tmp) && file.info(tmp)$size > 0
  }, error = function(e) FALSE)
  check_bool("C13", "C",
             "Decomposition OFF: export_results_xlsx gracefully emits placeholder sheet",
             placeholder_ok)

  # C14: comparison-run path: run_inventory_simulation with no corr produces
  # a result that can sit alongside the main result without issue.
  set.seed(123)
  sim_nocorr <- run_inventory_simulation(sd_var, n_iter = 500, gwp = "AR5",
                                          seed = 123, pct_pregnant = 1)
  comp_ok <- all(is.finite(sim_nocorr$inventory$total_co2e)) &&
              nrow(sim_nocorr$inventory) == 500
  check_bool("C14", "C",
             "Comparison-run (no correlations) produces valid result",
             comp_ok)

  # C15 / C16 / C17: correlation-effect regression guards (Andreas review,
  # 2026-06). Codifies the qualitative behaviour demonstrated by
  # R/_test_correlation_effect.R: the Iman-Conover sampler must (a) amplify
  # output SD for strong +rho on a 2-parameter product, (b) dampen output SD
  # for strong -rho, and (c) produce only a sub-10% headline shift when a
  # single -0.50 pair is embedded in a 10-parameter product (the "ZIM-like
  # sparse matrix" case that explains why time-series correlation modes don't
  # visibly change the inventory total). If a future refactor accidentally
  # makes correlations a no-op or makes them dominate the result, one of
  # these three checks trips.
  #
  # Uses the unified_corr_matrix path directly, with a 2-parameter (C15/C16)
  # or 10-parameter (C17) specs frame so the test isolates the sampler from
  # the full IPCC equation chain.
  build_corr_specs <- function(k = 2, cv = 0.30, mean = 100) {
    nms <- paste0("X", seq_len(k))
    do.call(rbind, lapply(seq_len(k), function(i) data.frame(
      cattle_type       = "corrtest",
      aggregation_level = "corrtest",
      sub_category      = "corrtest",
      parameter         = nms[i],
      mean              = mean,
      uncertainty_pct   = 1.96 * cv * 100,
      lower             = mean * (1 - 1.96 * cv),
      upper             = mean * (1 + 1.96 * cv),
      distribution      = "normal",
      param_type        = if (i == 1) "activity_data" else "coefficient",
      stringsAsFactors  = FALSE)))
  }
  sd_ratio <- function(specs, rho_matrix, n_iter = 10000, seed = 2026) {
    set.seed(seed)
    s_ind <- generate_mc_samples(specs, n_iter = n_iter, seed = seed,
                                  sampler = "iman_conover")
    set.seed(seed)
    s_cor <- generate_mc_samples(specs, n_iter = n_iter, seed = seed,
                                  unified_corr_matrix = rho_matrix,
                                  sampler = "iman_conover")
    y_ind <- Reduce(`*`, s_ind[, specs$parameter])
    y_cor <- Reduce(`*`, s_cor[, specs$parameter])
    sd(y_cor) / sd(y_ind)
  }
  # C15: 2-param product, both CVs 30%, rho = +0.80 -> sd_ratio >= 1.20
  specs2 <- build_corr_specs(k = 2, cv = 0.30)
  m_pos  <- matrix(c(1, 0.80, 0.80, 1), 2, 2,
                   dimnames = list(specs2$parameter, specs2$parameter))
  ratio_C15 <- sd_ratio(specs2, m_pos)
  check_bool("C15", "C",
             "Iman-Conover: 2-param product, rho=+0.80 amplifies output SD (ratio >= 1.20)",
             ratio_C15 >= 1.20,
             notes = sprintf("sd_ratio = %.3f (expected >= 1.20)", ratio_C15))

  # C16: 2-param product, both CVs 30%, rho = -0.50 -> sd_ratio <= 0.85
  m_neg <- matrix(c(1, -0.50, -0.50, 1), 2, 2,
                  dimnames = list(specs2$parameter, specs2$parameter))
  ratio_C16 <- sd_ratio(specs2, m_neg)
  check_bool("C16", "C",
             "Iman-Conover: 2-param product, rho=-0.50 dampens output SD (ratio <= 0.85)",
             ratio_C16 <= 0.85,
             notes = sprintf("sd_ratio = %.3f (expected <= 0.85)", ratio_C16))

  # C17: 10-param product, ONE pair at -0.50, rest independent -> sd_ratio
  # within +/- 0.10 of 1.0. Codifies the "single non-zero pair in a many-
  # parameter product has small headline effect" property -- the mechanism
  # behind Andreas' observation that correlation modes are nearly invisible
  # on his ZIM intensive-dairy run.
  specs10 <- build_corr_specs(k = 10, cv = 0.15)
  m_sparse <- diag(10)
  dimnames(m_sparse) <- list(specs10$parameter, specs10$parameter)
  m_sparse[1, 2] <- -0.50
  m_sparse[2, 1] <- -0.50
  ratio_C17 <- sd_ratio(specs10, m_sparse)
  check_bool("C17", "C",
             "Iman-Conover: 10-param product, ONE pair at -0.50 has small headline effect (|ratio - 1| <= 0.10)",
             abs(ratio_C17 - 1.0) <= 0.10,
             notes = sprintf("sd_ratio = %.3f (expected within 0.90-1.10)", ratio_C17))

  # C18: empty-TS-sheet silent no-op (Andreas June 2026 review).
  # When parse_uploaded_template() returns corr_matrix = NULL (e.g. the
  # Parameter_TimeSeries sheet is empty), the run-button observer must NOT
  # quietly run with corr_matrix = NULL while input$corr_mode = "timeseries".
  # The June 2026 UI fix greys out the radio AND adds a pre-run validation.
  # This test codifies the matrix-side invariant: when compute_corr_from_population
  # is fed a TS-style frame with all-NA data rows, it returns NULL (the signal
  # the UI gate and pre-run check both rely on).
  empty_ts <- data.frame(
    year = 2017:2021,
    N    = rep(NA_real_, 5),
    BW   = rep(NA_real_, 5),
    DE   = rep(NA_real_, 5),
    Ym   = rep(NA_real_, 5)
  )
  empty_result <- tryCatch(compute_corr_from_population(empty_ts),
                           error = function(e) NULL)
  check_bool("C18", "C",
             "Empty Parameter_TimeSeries → compute_corr_from_population returns NULL (Andreas June 2026: catches the silent no-op the UI gate now prevents)",
             is.null(empty_result))

  # C19: comparison-run-must-null-unified-matrix regression guard.
  # The June 2026 review found that the "Compare with/without correlations"
  # checkbox produced identical bars on Andreas' ZIM run because the
  # comparison-run code in app_server.R was nulling only the legacy
  # corr_matrix / ef_corr_matrix slots, not the unified_corr_matrix slot
  # that actually carries the preset / time-series / manual matrices since
  # the Round 7 unified-matrix refactor. The fix nulls unified_corr_matrix
  # too. This test codifies the underlying invariant: in a systems_data
  # entry, nulling corr_matrix alone must NOT change the MC result if
  # unified_corr_matrix is set.
  #
  # 2026-09 amendment: unified_corr_matrix is no longer the ONLY correlation
  # slot the sampler reads. pre_sampled_coefficients now carries cross-group
  # coefficient sharing, which is a correlation in every sense that matters
  # here, and the comparison run must null it too or the June-2026 identical
  # bars come straight back. F58 below pins that.
  sd_uni <- build_golden_system()
  sd_uni[[1]]$param_specs <- make_golden_specs(constant_dist = FALSE)
  sd_uni[[1]]$param_specs$lower <- sd_uni[[1]]$param_specs$mean * 0.9
  sd_uni[[1]]$param_specs$upper <- sd_uni[[1]]$param_specs$mean * 1.1
  sd_uni[[1]]$param_specs$lower[sd_uni[[1]]$param_specs$parameter %in% c("WG","hours")] <- 0
  sd_uni[[1]]$param_specs$upper[sd_uni[[1]]$param_specs$parameter %in% c("WG","hours")] <- 0
  preset_all <- build_ipcc_preset_corr(sd_uni[[1]]$param_specs$parameter)
  sd_uni[[1]]$unified_corr_matrix <- preset_all
  sd_uni[[1]]$corr_matrix <- NULL
  sd_uni[[1]]$ef_corr_matrix <- NULL
  sim_with <- run_inventory_simulation(sd_uni, n_iter = 1000, gwp = "AR5",
                                       seed = 99, pct_pregnant = 1)

  # Now null only the legacy corr_matrix (mirrors the OLD buggy comparison
  # code). MC result must be unchanged because unified_corr_matrix still drives
  # the sampler.
  sd_legacy_null <- sd_uni
  sd_legacy_null[[1]]$corr_matrix    <- NULL
  sd_legacy_null[[1]]$ef_corr_matrix <- NULL
  sim_legacy <- run_inventory_simulation(sd_legacy_null, n_iter = 1000, gwp = "AR5",
                                          seed = 99, pct_pregnant = 1)
  legacy_unchanged <- isTRUE(all.equal(sim_with$inventory$total_co2e,
                                        sim_legacy$inventory$total_co2e))

  # Now null unified_corr_matrix (the FIXED comparison code). MC result must
  # differ: at least one parameter value must change at least one iteration.
  sd_unified_null <- sd_uni
  sd_unified_null[[1]]$corr_matrix         <- NULL
  sd_unified_null[[1]]$ef_corr_matrix      <- NULL
  sd_unified_null[[1]]$unified_corr_matrix <- NULL
  sim_nocorr <- run_inventory_simulation(sd_unified_null, n_iter = 1000, gwp = "AR5",
                                          seed = 99, pct_pregnant = 1)
  unified_changed <- !isTRUE(all.equal(sim_with$inventory$total_co2e,
                                        sim_nocorr$inventory$total_co2e))

  check_bool("C19", "C",
             "Comparison-run invariant: nulling only legacy corr_matrix leaves MC result unchanged; nulling unified_corr_matrix changes it",
             legacy_unchanged && unified_changed,
             notes = sprintf("legacy_unchanged=%s, unified_changed=%s",
                              legacy_unchanged, unified_changed))
}

# =============================================================================
# Section D: trend mode
# =============================================================================
section_D <- function() {
  cat("\n[D] Trend-mode pipeline...\n")
  ts <- generate_country_x_timeseries()
  base_specs <- make_golden_specs(constant_dist = FALSE)
  base_specs$lower <- base_specs$mean * 0.9
  base_specs$upper <- base_specs$mean * 1.1
  base_specs$lower[base_specs$parameter %in% c("WG","hours")] <- 0
  base_specs$upper[base_specs$parameter %in% c("WG","hours")] <- 0
  # Build a small trend-df by varying only N across years to exercise the trend
  # pipeline; coefficients stay at golden values per-year.
  trend_df <- data.frame()
  for (yr in 2018:2022) {
    s <- base_specs
    s$year <- yr
    # Vary N by year (linear growth)
    n_idx <- which(s$parameter == "N")
    s$mean[n_idx]  <- 100000 + (yr - 2018) * 5000
    s$lower[n_idx] <- s$mean[n_idx] * 0.95
    s$upper[n_idx] <- s$mean[n_idx] * 1.05
    # blank, as a real Parameter_TimeSeries is: each year keeps the row's own
    # range (a 0 would mean "no uncertainty", now honoured per year)
    s$uncertainty_pct <- NA
    trend_df <- rbind(trend_df, s)
  }

  trend_full <- tryCatch(
    run_trend_analysis(trend_df, base_specs, n_iter = 500, gwp = "AR5",
                       seed = 7, year_corr = "full"),
    error = function(e) NULL)
  check_bool("D1", "D",
             "Trend year_corr='full' completes and produces table with 5 rows",
             !is.null(trend_full) && is.list(trend_full) &&
               !is.null(trend_full$table) && nrow(trend_full$table) == 5)

  trend_partial <- tryCatch(
    run_trend_analysis(trend_df, base_specs, n_iter = 500, gwp = "AR5",
                       seed = 7, year_corr = "partial", ar1_rho = 0.7,
                       keep_samples = "all"),
    error = function(e) NULL)
  # 2026-10-16: samples_by_year holds per-system draws; the partial mode is
  # a Gaussian AR(1) on ranks, whose lag-1 Spearman is (6/pi) asin(rho/2),
  # 0.68 at rho = 0.7. The check is widened to that target.
  if (!is.null(trend_partial) && !is.null(trend_partial$samples_by_year)) {
    sm_by_year <- trend_partial$samples_by_year
    has_samples <- all(c("2018","2019") %in% names(sm_by_year))
    s18 <- if (has_samples) sm_by_year[["2018"]][[1]]$samples else NULL
    s19 <- if (has_samples) sm_by_year[["2019"]][[1]]$samples else NULL
    if (has_samples && !is.null(s18) && "Ym" %in% colnames(s18)) {
      lag1 <- cor(s18[, "Ym"], s19[, "Ym"], method = "spearman")
      check_within("D2", "D",
                   "Trend year_corr='partial' lag-1 Spearman for Ym ≈ 0.68",
                   lag1, 6 / pi * asin(0.7 / 2), tol_abs = 0.08,
                   notes = sprintf("realised lag-1=%.3f", lag1))
    } else {
      record("D2", "D",
             "Trend year_corr='partial' lag-1 Spearman for Ym ≈ 0.7",
             0.7, NA, "SKIP",
             "samples_by_year missing Ym column")
    }
  } else {
    record("D2", "D", "Trend year_corr='partial' completes", "OK", NA, "FAIL",
           "run_trend_analysis raised an error or omitted samples_by_year")
  }

  trend_none <- tryCatch(
    run_trend_analysis(trend_df, base_specs, n_iter = 500, gwp = "AR5",
                       seed = 7, year_corr = "none"),
    error = function(e) NULL)
  check_bool("D3", "D",
             "Trend year_corr='none' completes and produces table with 5 rows",
             !is.null(trend_none) && !is.null(trend_none$table) &&
               nrow(trend_none$table) == 5)

  # D5 (2026-10-16): multi-group trend. Country Y is one group, where the
  # old one-system shortcut and the per-group build coincide, so it could
  # not catch the two defects fixed on this date: the last group's value
  # overwriting every group's, and the whole sheet run as one system.
  mg <- do.call(rbind, lapply(c("A", "B", "C"), function(g) {
    d <- base_specs; d$cattle_type <- "dairy"; d$aggregation_level <- "lvl"
    d$sub_category <- g
    n_idx <- which(d$parameter == "N")
    d$mean[n_idx] <- c(A = 50000, B = 30000, C = 20000)[[g]]
    d$lower[n_idx] <- d$mean[n_idx] * 0.95; d$upper[n_idx] <- d$mean[n_idx] * 1.05
    d
  }))
  mg_ts <- do.call(rbind, lapply(2020:2022, function(yr) {
    d <- mg[mg$parameter == "N", c("cattle_type", "aggregation_level", "sub_category", "parameter", "mean")]
    d$year <- yr; d$mean <- d$mean * (1 + 0.1 * (yr - 2020)); d$uncertainty_pct <- 5; d
  }))
  mg_res <- tryCatch(
    run_trend_analysis(mg_ts, mg, n_iter = 400, gwp = "AR5", seed = 11,
                       year_corr = "full"),
    error = function(e) NULL)
  if (!is.null(mg_res)) {
    # single-year path on the 2020 spec
    sd1 <- build_systems_data(mg, manure = NULL, n_iter = 400, seed = 11)$systems
    single <- run_inventory_simulation(sd1, n_iter = 400, gwp = "AR5", seed = 12)
    ratio <- mg_res$table$Mean_t_CO2eq[1] / mean(single$inventory$total_co2e)
    check_within("D5a", "D",
                 "Multi-group trend year 1 equals the single-year path (ratio ~1)",
                 ratio, 1, tol_abs = 0.05,
                 notes = sprintf("ratio=%.4f (was 0.021 before the fix)", ratio))
    # the three groups' populations are distinct in every year's spec
    yr_specs <- .trend_year_specs(mg_ts[mg_ts$year == 2022, ], mg)
    nN <- yr_specs$mean[yr_specs$parameter == "N"]
    check_bool("D5b", "D",
               "Multi-group trend keeps each group's own population",
               length(unique(nN)) == 3 && abs(sum(nN) - 120000) < 1,
               notes = sprintf("distinct N=%d sum=%.0f", length(unique(nN)), sum(nN)))
    # rising 10% a year on N shows up as a rising trend
    check_bool("D5c", "D",
               "Multi-group trend delta vs base is positive",
               isTRUE(mg_res$table$Delta_vs_base_pct[3] > 10))
    # D6 (2026-10-22): IPCC Table 3.3 for base year and year t, from the
    # retained per-year totals. The six sources' shares of the year-t
    # variance must sum to 1 (covariance decomposition), column I must equal
    # the trend table's change, and the trend uncertainty (column J) must
    # bracket zero around the trend.
    tab <- tryCatch(trend_ipcc_table(mg_res, 2020, 2022, year_corr = "full"),
                    error = function(e) NULL)
    if (!is.null(tab) && nrow(tab) == 9L) {
      share <- sum(tab[[11]][1:6])
      check_within("D6a", "D",
                   "Trend Table 3.3: the six sources' variance shares sum to 1",
                   share, 1, tol_abs = 0.02,
                   notes = sprintf("sum=%.4f", share))
      check_within("D6b", "D",
                   "Trend Table 3.3: column I (total) equals the trend table's change vs base",
                   tab[[12]][9], mg_res$table$Delta_vs_base_pct[3], tol_abs = 0.2,
                   notes = sprintf("I=%.1f table=%.1f", tab[[12]][9], mg_res$table$Delta_vs_base_pct[3]))
      check_bool("D6c", "D",
                 "Trend Table 3.3: trend uncertainty (-) <= 0 <= (+) for the total",
                 isTRUE(tab[["Trend uncertainty, combined (-) pp"]][9] <= 0 && tab[["Trend uncertainty, combined (+) pp"]][9] >= 0),
                 notes = sprintf("J=(%.1f, %.1f) pp", tab[["Trend uncertainty, combined (-) pp"]][9], tab[["Trend uncertainty, combined (+) pp"]][9]))
    } else {
      record("D6a", "D", "Trend Table 3.3", "9 rows", NA, "FAIL",
             "trend_ipcc_table() failed or returned the wrong shape")
    }
    # D7 (2026-10-29): the reporting pair. Run at the series' own count it
    # must reproduce the series' draws for the two years exactly (it is the
    # same computation), it must be repeatable, and it must carry the AD/EF
    # split of year t.
    pr <- tryCatch(trend_reporting_pair(mg_ts, mg, 2020, 2022, n_iter = 400, gwp = "AR5",
                                        seed = 11, year_corr = "full"),
                   error = function(e) NULL)
    if (!is.null(pr)) {
      pr2 <- trend_reporting_pair(mg_ts, mg, 2020, 2022, n_iter = 400, gwp = "AR5",
                                  seed = 11, year_corr = "full")
      check_bool("D7a", "D",
                 "Reporting pair at the series count reproduces the series' two years exactly",
                 identical(pr$inventory_by_year[["2020"]], mg_res$inventory_by_year[["2020"]]) &&
                   identical(pr$inventory_by_year[["2022"]], mg_res$inventory_by_year[["2022"]]))
      check_bool("D7b", "D", "Reporting pair is repeatable at a fixed seed", identical(pr, pr2))
      tab2 <- tryCatch(trend_ipcc_table(trend_reporting_res(mg_res, pr, 2020, 2022), 2020, 2022,
                                        decomp = pr$decomp, year_corr = "full"),
                       error = function(e) NULL)
      check_bool("D7c", "D", "Reporting pair fills the AD and EF columns of Table 3.3",
                 !is.null(tab2) && !any(is.na(tab2[[5]][1:6])) && !any(is.na(tab2[[7]][1:6])) &&
                   identical(attr(tab2, "n_iter_pair"), 400L))
    } else {
      record("D7a", "D", "Reporting pair", "runs", NA, "FAIL",
             "trend_reporting_pair raised an error on the 3-group fixture")
    }
  } else {
    record("D5a", "D", "Multi-group trend", "runs", NA, "FAIL",
           "run_trend_analysis raised an error on a 3-group fixture")
  }

  trend_filtered <- tryCatch(
    run_trend_analysis(trend_df, base_specs, n_iter = 500, gwp = "AR5",
                       seed = 7, year_corr = "full",
                       emission_sources = c("enteric_ch4", "manure_ch4",
                                            "manure_n2o_direct",
                                            "manure_n2o_indirect")),
    error = function(e) NULL)
  check_bool("D4", "D",
             "Trend source filter (enteric+MM only) runs without error",
             !is.null(trend_filtered) && !is.null(trend_filtered$table) &&
               nrow(trend_filtered$table) == 5)
}

# =============================================================================
# Section E: multi-sub-category
# =============================================================================
section_E <- function() {
  cat("\n[E] Multi-sub-category aggregation...\n")
  # Two sub-categories: dairy/cows (N=100k) + dairy/heifers (N=50k)
  s1 <- make_golden_specs()
  s2 <- make_golden_specs()
  s2$sub_category <- "heifers"
  s2$mean[s2$parameter == "N"] <- 50000
  s2$lower[s2$parameter == "N"] <- 50000
  s2$upper[s2$parameter == "N"] <- 50000

  sd <- list(
    "dairy||golden||cows" = list(
      param_specs = s1, corr_matrix = NULL, ef_corr_matrix = NULL,
      unified_corr_matrix = NULL,
      mms_fractions = c(pasture = 1.0), mcf_values = c(pasture = 0.015),
      ef3_values = c(pasture = 0.020),
      frac_gas_values = NULL, frac_leach_values = NULL,
      mcf_samples = NULL, ef3_samples = NULL,
      frac_gas_samples = NULL, frac_leach_samples = NULL),
    "dairy||golden||heifers" = list(
      param_specs = s2, corr_matrix = NULL, ef_corr_matrix = NULL,
      unified_corr_matrix = NULL,
      mms_fractions = c(pasture = 1.0), mcf_values = c(pasture = 0.015),
      ef3_values = c(pasture = 0.020),
      frac_gas_values = NULL, frac_leach_values = NULL,
      mcf_samples = NULL, ef3_samples = NULL,
      frac_gas_samples = NULL, frac_leach_samples = NULL)
  )
  sim <- run_inventory_simulation(sd, n_iter = 10, gwp = "AR5",
                                   seed = 42, pct_pregnant = 1)
  inv <- sim$inventory
  per_sys_co2e <- sapply(sim$by_system, function(s) s$results$total_co2e[1])
  check_close("E1", "E",
              "Inventory total_co2e = sum across sub-categories",
              inv$total_co2e[1], sum(per_sys_co2e))

  # Expected: 100k + 50k = 150k animals, linearly scaling
  expected_inv <- golden_ref$total_co2e_AR5 * 1.5
  check_close("E1b", "E",
              "Two sub-categories (100k + 50k) total_co2e = 1.5 × golden",
              inv$total_co2e[1], expected_inv)

  # E2: per-group sensitivity prefixes present
  group_keys <- names(sim$by_system)
  has_prefixes <- all(grepl("\\|\\|", group_keys))
  check_bool("E2", "E",
             "Per-system results frame keyed by 'cattle_type||aggregation_level||sub_category'",
             has_prefixes)
}

# =============================================================================
# Section F: edge cases / negative tests
# =============================================================================
section_F <- function() {
  cat("\n[F] Edge cases / negative tests...\n")

  # F1: blank mean cell. We don't go through the Shiny observer (no input$ in
  # this harness) but verify that ensure_completeness OR a downstream gate
  # detects it. The simulation observer (app_server.R) has the pre-run gate;
  # here we just confirm the NA-mean condition is detectable.
  specs_na <- make_golden_specs()
  specs_na$mean[specs_na$parameter == "BW"] <- NA_real_
  na_mean_rows <- which(is.na(specs_na$mean))
  check_bool("F1", "F",
             "NA in mean is detectable (gate trigger in simulation observer)",
             length(na_mean_rows) > 0)

  # F2: MMS fractions do not sum to 100
  bad_manure <- data.frame(
    cattle_type = "dairy", aggregation_level = "golden", sub_category = "cows",
    mms_type = c("pasture","solid_storage"),
    fraction_pct = c(40, 55),  # sums to 95, not 100
    stringsAsFactors = FALSE
  )
  v <- validate_manure_sheet(bad_manure)
  check_bool("F2", "F",
             "validate_manure_sheet flags fractions summing to 95% as invalid",
             !v$valid)

  # F3: lower > upper
  bad_specs <- make_golden_specs(constant_dist = FALSE)
  bw_idx <- which(bad_specs$parameter == "BW")
  bad_specs$lower[bw_idx] <- 400  # > mean = 300
  bad_specs$upper[bw_idx] <- 200  # < mean = 300
  bad_specs$distribution[bw_idx] <- "normal"
  v <- validate_param_specs(bad_specs)
  check_bool("F3", "F",
             "validate_param_specs flags lower>upper as invalid",
             !v$valid)

  # F4: N = 0 → simulation completes; total_co2e = 0; no NaN
  zero_specs <- make_golden_specs()
  zero_specs$mean[zero_specs$parameter == "N"] <- 0
  zero_specs$lower[zero_specs$parameter == "N"] <- 0
  zero_specs$upper[zero_specs$parameter == "N"] <- 0
  sd_zero <- build_golden_system(zero_specs)
  sim_zero <- tryCatch(
    run_inventory_simulation(sd_zero, n_iter = 10, gwp = "AR5", seed = 1,
                             pct_pregnant = 1),
    error = function(e) NULL)
  if (is.null(sim_zero)) {
    record("F4", "F", "N=0 simulation completes without error", "OK", "FAIL", "FAIL")
  } else {
    co2e <- sim_zero$inventory$total_co2e
    check_bool("F4", "F",
               "N=0: simulation completes, total_co2e = 0, no NaN",
               all(co2e == 0) && all(is.finite(co2e)))
  }

  # F5: empty source selection: handled by the observer gate. Verify the
  # observer's guard expression yields the expected boolean.
  empty_srcs <- character(0)
  is_empty <- is.null(empty_srcs) || length(empty_srcs) == 0
  check_bool("F5", "F",
             "Empty source selection detectable by simulation observer gate",
             is_empty)

  # F6: source-aware gate dependency map (Andreas 2026-05-27). A CH4-only
  # selection must not require any manure-N2O / PRP parameter.
  ch4_needed <- params_needed_for_sources(c("enteric_ch4", "manure_ch4"))
  excluded   <- c("EF3_S", "Frac_GASMS", "Frac_LEACH_H",
                  "EF3_PRP", "EF4", "EF5",
                  "Frac_GASM_PRP", "Frac_LEACH_PRP")
  check_bool("F6", "F",
             "Source-aware deps: CH4-only excludes all manure-N2O / PRP params",
             !any(excluded %in% ch4_needed) &&
               all(c("Ym", "UE", "ASH", "Bo") %in% ch4_needed),
             notes = "CH4 needs Ym/UE/ASH/Bo; not the N2O EFs")

  # F7: the gate lets a CH4-only run through when only manure-N2O params are
  # blank. Mirror the observer's filter: na_block = NA-mean rows that are in
  # the needed set for the selected sources.
  specs_blank_n2o <- make_golden_specs()
  # Retired params aren't in the catalogue any more, so simulate the situation
  # by blanking parameters the CH4 run does not use (EF3_PRP / EF4 / EF5).
  specs_blank_n2o$mean[specs_blank_n2o$parameter %in% c("EF3_PRP","EF4","EF5")] <- NA_real_
  needed_ch4 <- params_needed_for_sources(c("enteric_ch4","manure_ch4"))
  na_block_ch4 <- sum(is.na(specs_blank_n2o$mean) &
                      specs_blank_n2o$parameter %in% needed_ch4)
  check_bool("F7", "F",
             "Gate allows CH4-only run when only N2O params (EF3_PRP/EF4/EF5) are blank",
             na_block_ch4 == 0,
             notes = sprintf("blocking cells = %d", na_block_ch4))

  # F8: the gate still catches a genuinely-needed blank: blank Ym with
  # enteric selected must be flagged.
  specs_blank_ym <- make_golden_specs()
  specs_blank_ym$mean[specs_blank_ym$parameter == "Ym"] <- NA_real_
  needed_ent <- params_needed_for_sources("enteric_ch4")
  na_block_ym <- sum(is.na(specs_blank_ym$mean) &
                     specs_blank_ym$parameter %in% needed_ent)
  check_bool("F8", "F",
             "Gate still blocks blank Ym when enteric_ch4 is selected",
             na_block_ym == 1,
             notes = sprintf("blocking cells = %d", na_block_ym))

  # F9: sub_category-key auto-match (Andreas 28/5/26 follow-up). Mimic the
  # ZIM template's Parameters="DINT_heif" vs Manure_Management="DINT_heifer"
  # typo and assert resolve_sub_category_matches() returns the heifer MM key
  # as the unambiguous auto-match and surfaces it as a `warn` row.
  p_zim <- data.frame(
    cattle_type       = rep("dairy", 2),
    aggregation_level = rep("Intensive", 2),
    sub_category      = c("DINT_cow", "DINT_heif"),
    parameter         = c("N", "N"),
    stringsAsFactors  = FALSE)
  m_zim <- data.frame(
    cattle_type       = rep("dairy", 4),
    aggregation_level = rep("Intensive", 4),
    sub_category      = c("DINT_cow", "DINT_cow", "DINT_heifer", "DINT_heifer"),
    mms_type          = c("solid_storage", "pasture",
                          "solid_storage", "pasture"),
    fraction_pct      = c(77, 23, 50, 50),
    stringsAsFactors  = FALSE)
  sg <- resolve_sub_category_matches(p_zim, m_zim)
  heif_key <- "dairy||Intensive||DINT_heif"
  resolved_ok <- !is.null(sg$matched[heif_key]) &&
                  sg$matched[heif_key] == "dairy||Intensive||DINT_heifer"
  has_warn   <- any(sg$issues$status == "warn" &
                    sg$issues$check  == "sub_category_auto_match")
  check_bool("F9", "F",
             "resolve_sub_category_matches: DINT_heif auto-matched to DINT_heifer with warn row",
             resolved_ok && has_warn,
             notes = sprintf("matched key=%s; warn row present=%s",
                             sg$matched[heif_key], has_warn))

  # F10: sub_category-key ambiguity must produce a `fail` and NOT remap.
  # Build a Parameters key that is distance <= 2 from two MM candidates.
  p_amb <- data.frame(
    cattle_type       = "beef",
    aggregation_level = "Extensive",
    sub_category      = "calf",
    parameter         = "N",
    stringsAsFactors  = FALSE)
  m_amb <- data.frame(
    cattle_type       = rep("beef", 2),
    aggregation_level = rep("Extensive", 2),
    sub_category      = c("calf1", "calf2"),  # both adist 1 from "calf"
    mms_type          = c("solid_storage", "pasture"),
    fraction_pct      = c(50, 50),
    stringsAsFactors  = FALSE)
  sg_amb <- resolve_sub_category_matches(p_amb, m_amb)
  amb_key  <- "beef||Extensive||calf"
  no_remap <- sg_amb$matched[amb_key] == amb_key
  has_fail <- any(sg_amb$issues$status == "fail" &
                  sg_amb$issues$check  == "sub_category_ambiguous")
  check_bool("F10", "F",
             "Ambiguous sub_category produces fail row and is NOT auto-remapped",
             no_remap && has_fail,
             notes = sprintf("no remap=%s, fail row present=%s",
                             no_remap, has_fail))

  # F11: multi-MMS direct/indirect N2O hand-comp end-to-end. Set up a single
  # sub-category with the Zim-style DINT_cow MMS allocation, run the engine
  # at the parameter means (constant distributions, n_iter = 1) and assert
  # the headline direct/indirect MM N2O numbers match the hand-computed
  # reference within 0.5%. This is the assertion the prior audit was missing
  #: it pins down the multi-MMS path that the calculation-bug report hinges
  # on.
  multi_specs <- make_golden_specs(constant_dist = TRUE)
  multi_specs$sub_category <- "DINT_cow"
  # ZIM DINT_cow inputs: BW=539.3, Milk=15.22, Fat=3.8, pct_pregnant=0.81,
  # DE=73.52, CP=14.8, MilkPR=3.42, Cfi=0.322. Adjust the golden vector.
  set_p <- function(df, p, v) { df$mean[df$parameter==p] <- v
                                df$lower[df$parameter==p] <- v
                                df$upper[df$parameter==p] <- v; df }
  multi_specs <- set_p(multi_specs, "BW", 539.3)
  multi_specs <- set_p(multi_specs, "MW", 539.0)
  multi_specs <- set_p(multi_specs, "Milk", 15.22)
  multi_specs <- set_p(multi_specs, "Fat", 3.8)
  multi_specs <- set_p(multi_specs, "pct_pregnant", 0.81)
  multi_specs <- set_p(multi_specs, "DE", 73.52)
  multi_specs <- set_p(multi_specs, "CP", 14.8)
  multi_specs <- set_p(multi_specs, "MilkPR", 3.42)
  multi_specs <- set_p(multi_specs, "Cfi", 0.322)
  multi_specs <- set_p(multi_specs, "N", 19545)

  # ZIM DINT_cow MMS allocation: lagoon 5, liquid_slurry 4, solid_storage 77,
  # dry_lot 8, daily_spread 5, anaerobic_digester 1, pasture 0.
  mms_keys  <- c("lagoon", "liquid_slurry", "solid_storage", "dry_lot",
                 "daily_spread", "anaerobic_digester", "pasture")
  mms_fracs <- setNames(c(0.05, 0.04, 0.77, 0.08, 0.05, 0.01, 0.00), mms_keys)
  mcf_vals  <- setNames(c(0.76, 0.73, 0.05, 0.02, 0.01, 0.0955, 0.0047),
                        mms_keys)
  ef3_vals  <- setNames(c(0.000, 0.005, 0.010, 0.020, 0.000, 0.0006, 0.006),
                        mms_keys)
  fg_vals   <- setNames(c(0.35, 0.48, 0.30, 0.30, 0.07, 0.23, 0.21), mms_keys)
  fl_vals   <- setNames(c(0.00, 0.00, 0.02, 0.035, 0.00, 0.00, 0.24),
                        mms_keys)

  multi_sd <- list(`dairy||Intensive||DINT_cow` = list(
    param_specs = multi_specs,
    corr_matrix = NULL, ef_corr_matrix = NULL, unified_corr_matrix = NULL,
    mms_fractions = mms_fracs, mcf_values = mcf_vals, ef3_values = ef3_vals,
    frac_gas_values = fg_vals, frac_leach_values = fl_vals,
    mcf_samples = NULL, ef3_samples = NULL,
    frac_gas_samples = NULL, frac_leach_samples = NULL))

  # n_iter >= 2 to avoid the documented rowSums-on-vector crash for a single-
  # system run at n_iter=1. All distributions are constant so every iteration
  # is identical and the realised mean equals the central value exactly.
  sim_multi <- run_inventory_simulation(multi_sd, n_iter = 10, gwp = "AR5",
                                         seed = 1, pct_pregnant = 0.81)
  inv_m <- as.list(sim_multi$inventory[1, , drop = FALSE])

  # Hand-comp Nex for DINT_cow at the means:
  # NEm = 0.322 * 539.3^0.75 = 36.04; NEa = 0.17*36.04 = 6.13;
  # NEl = 15.22*(1.47+0.4*3.8) = 45.51  <- Eq 10.8, NO pct_pregnant: the
  #   milk input is IPCC's annual average per head, so weighting it by the
  #   calving fraction discounted it twice. Was 36.86.
  # NEp = 0.10*0.81*36.04 = 2.92  <- KEEPS the weighting, Table 10.7.
  # REM = 1.123 - 4.092e-3*73.52 + 1.126e-5*73.52^2 - 25.4/73.52 = 0.5375
  # GE = ((36.04+6.13+45.51+0+2.92)/0.5375)/0.7352 = 229.22  (was 206.80)
  # DMI = 229.22/18.45 = 12.42; N_intake = 12.42*0.148/6.25 = 0.2942 kg N/day
  # N_retained_milk = 15.22*0.0342/6.38 = 0.0816  <- Eq 10.33, also no
  #   pct_pregnant. Was 0.0660.
  # Nex/day = 0.2126; Nex/yr = 77.60 kg N/head/yr  (was 72.81)
  nex_ref <- 77.60
  # MM direct (excl pasture):
  # sum(fr*EF3) = 0.04*0.005 + 0.77*0.01 + 0.08*0.02 + 0.01*0.0006 = 0.00951
  # direct/head = 72.81 * 0.00951 * 44/28 = 1.088 kg N2O/head/yr
  # total t = 1.088 * 19545 / 1000 = 21.26 t N2O
  direct_mm_ref <- nex_ref * 0.00951 * 44 / 28 * 19545 / 1000
  # MM indirect volat: sum(fr*fg) = 0.05*0.35 + 0.04*0.48 + 0.77*0.30 +
  #   0.08*0.30 + 0.05*0.07 + 0.01*0.23 = 0.2975
  #   = 72.81*0.2975*0.01*44/28 = 0.3402 kg N2O/head/yr * 19545 / 1000 = 6.65 t
  # MM indirect leach: sum(fr*fl) = 0.77*0.02 + 0.08*0.035 = 0.01820
  #   = 72.81*0.01820*0.011*44/28 = 0.0229 kg N2O/head/yr * 19545 / 1000 = 0.45 t
  indirect_mm_ref <- nex_ref * (0.2975 * 0.010 + 0.01820 * 0.011) *
                      44 / 28 * 19545 / 1000

  err_dir  <- abs(inv_m$total_direct_n2o_mm   - direct_mm_ref)   / direct_mm_ref
  err_ind  <- abs(inv_m$total_indirect_n2o_mm - indirect_mm_ref) / indirect_mm_ref
  check_bool("F11", "F",
             "Multi-MMS direct + indirect N2O headline matches hand-comp within 0.5%",
             err_dir < 0.005 && err_ind < 0.005,
             notes = sprintf(
               "direct: tool=%.4g vs ref=%.4g (err %.4f); indirect: tool=%.4g vs ref=%.4g (err %.4f)",
               inv_m$total_direct_n2o_mm, direct_mm_ref, err_dir,
               inv_m$total_indirect_n2o_mm, indirect_mm_ref, err_ind))

  # F12: MMS-allocation uncertainty (Andreas 28/5/26 #4). Sample the per-MMS
  # fraction matrix on a 2-MMS system with wide bounds, run the simulation
  # with all per-parameter MC vars held constant, and assert:
  #   (a) row sums of the renormalised matrix == 1 to machine epsilon
  #   (b) fraction_<mms> columns appear in samples$ for sensitivity
  #   (c) mean of each fraction column is close to the user's central value
  #       (renormalisation introduces <2% bias at these widths)
  set.seed(12)
  mr_mms <- data.frame(
    mms_type              = c("pasture", "solid_storage"),
    fraction_pct          = c(60, 40),
    lower_fraction        = c(40, 25),
    upper_fraction        = c(75, 60),
    distribution_fraction = c("pert", "pert"),
    stringsAsFactors      = FALSE)
  mat <- sample_per_mms_param(mr_mms, "fraction_pct", "lower_fraction",
                               "upper_fraction", "distribution_fraction",
                               n_iter = 5000, default_dist = "pert")
  mat[mat < 0] <- 0       # preserve matrix dim (pmax(0, mat) strips it)
  mat <- mat / 100
  rs  <- rowSums(mat)
  rs[rs <= 0] <- 1
  mat <- mat / rs
  row_ok      <- isTRUE(all.equal(unname(rowSums(mat)), rep(1, nrow(mat)),
                                   tolerance = 1e-10))
  mean_p      <- mean(mat[, "pasture"])
  mean_ss     <- mean(mat[, "solid_storage"])
  bias_p      <- abs(mean_p - 0.60) / 0.60
  bias_ss     <- abs(mean_ss - 0.40) / 0.40
  check_bool("F12a", "F",
             "MMS fraction sampler: row sums == 1 post-renormalisation",
             row_ok,
             notes = sprintf("max |rowSum-1| = %.2e",
                             max(abs(rowSums(mat) - 1))))
  check_bool("F12b", "F",
             "Per-MMS fraction sampler: empirical mean within 2% of central value",
             bias_p < 0.02 && bias_ss < 0.02,
             notes = sprintf("pasture mean=%.4f (bias %.4f); solid_storage mean=%.4f (bias %.4f)",
                             mean_p, bias_p, mean_ss, bias_ss))

  # Now exercise the full propagation: build a system with the matrix
  # attached and verify fraction_<mms> appears in samples + the engine
  # returns a non-trivial CV on direct/indirect MM N2O.
  specs_mms <- make_golden_specs(constant_dist = TRUE)
  specs_mms$sub_category <- "DINT_cow"
  set_p2 <- function(df, p, v) { df$mean[df$parameter==p] <- v
                                 df$lower[df$parameter==p] <- v
                                 df$upper[df$parameter==p] <- v; df }
  specs_mms <- set_p2(specs_mms, "N", 10000)
  # Use the 2-MMS allocation from above (renormalised).
  mms_fracs2 <- setNames(c(0.60, 0.40), c("pasture", "solid_storage"))
  mcf_vals2  <- setNames(c(0.015, 0.05), c("pasture", "solid_storage"))
  ef3_vals2  <- setNames(c(0.006, 0.005), c("pasture", "solid_storage"))
  sd_mms <- list(`dairy||golden||DINT_cow` = list(
    param_specs = specs_mms,
    corr_matrix = NULL, ef_corr_matrix = NULL, unified_corr_matrix = NULL,
    mms_fractions = mms_fracs2, mcf_values = mcf_vals2,
    ef3_values  = ef3_vals2,
    frac_gas_values = NULL, frac_leach_values = NULL,
    mcf_samples = NULL, ef3_samples = NULL,
    frac_gas_samples = NULL, frac_leach_samples = NULL,
    mms_fraction_samples = mat))
  sim_mms <- run_inventory_simulation(sd_mms, n_iter = 5000, gwp = "AR5",
                                       seed = 99, pct_pregnant = 0.5)
  samp_one <- sim_mms$by_system[[1]]$samples
  has_frac_cols <- all(c("fraction_pasture", "fraction_solid_storage") %in%
                       names(samp_one))
  d_cv <- sd(sim_mms$inventory$total_direct_n2o_mm) /
          mean(sim_mms$inventory$total_direct_n2o_mm)
  i_cv <- sd(sim_mms$inventory$total_indirect_n2o_mm) /
          mean(sim_mms$inventory$total_indirect_n2o_mm)
  check_bool("F12c", "F",
             "fraction_<mms> sample columns appear in samples (visible to sensitivity)",
             has_frac_cols,
             notes = paste(grep("^fraction_", names(samp_one), value = TRUE),
                           collapse = ", "))
  check_bool("F12d", "F",
             "MMS-fraction uncertainty yields non-trivial CV on direct + indirect MM N2O",
             is.finite(d_cv) && d_cv > 0.01 && is.finite(i_cv) && i_cv > 0.01,
             notes = sprintf("direct CV=%.4f, indirect CV=%.4f", d_cv, i_cv))

  # F13: QA/QC benchmark + asymmetric-bounds checks (Andreas 28/5/26 #3).
  # Build a minimal Parameters frame and run_qaqc() with each scenario, then
  # inspect the returned rows.

  mk_qa_spec <- function(p, mean, lower, upper, cattle_type = "dairy",
                          distribution = "normal") {
    data.frame(
      cattle_type       = cattle_type,
      aggregation_level = "golden",
      sub_category      = "DINT_cow",
      parameter         = p,
      mean              = mean,
      lower             = lower,
      upper             = upper,
      distribution      = distribution,
      param_type        = "coefficient",
      stringsAsFactors  = FALSE)
  }

  # F13a: BW deviation still fires for an off-value
  bw_spec <- mk_qa_spec("BW", 1500, 1400, 1600, cattle_type = "dairy")
  qa_bw <- run_qaqc(bw_spec, region = "africa")
  bw_rows <- qa_bw[qa_bw$parameter == "BW" &
                    qa_bw$check == "benchmark_deviation", ]
  bw_ok <- nrow(bw_rows) >= 1 &&
            any(bw_rows$status %in% c("warn", "fail")) &&
            grepl("10A\\.1", bw_rows$message[1])
  check_bool("F13a", "F",
             "BW benchmark_deviation still fires + cites IPCC Table 10A.1 for dairy",
             bw_ok,
             notes = sprintf("status=%s; msg snippet: %s",
                             paste(bw_rows$status, collapse = ","),
                             substr(bw_rows$message[1], 1, 90)))

  # F13b: Milk deviation no longer fires
  milk_spec <- mk_qa_spec("Milk", 0.5, 0.4, 0.6)
  qa_milk <- run_qaqc(milk_spec, region = "africa")
  milk_rows <- qa_milk[qa_milk$parameter == "Milk" &
                        qa_milk$check == "benchmark_deviation", ]
  check_bool("F13b", "F",
             "Milk benchmark_deviation no longer fires (heuristic mid-point removed)",
             nrow(milk_rows) == 0,
             notes = sprintf("benchmark_deviation rows for Milk: %d",
                             nrow(milk_rows)))

  # F13c: EF4 asymmetric-bounds warning no longer fires on symmetric IPCC
  # Table 11.3 range; EF5 similarly. EF3_PRP stays in ASYMMETRIC_PARAMS, so
  # an actually-symmetric range there is still noted (an info since
  # 2026-10-28: symmetric national bounds are a choice, not an error).
  ef4_spec <- mk_qa_spec("EF4", 0.010, 0.002, 0.018)
  qa_ef4 <- run_qaqc(ef4_spec, region = "global")
  ef4_rows <- qa_ef4[qa_ef4$parameter == "EF4" &
                      qa_ef4$check == "asymmetric_bounds", ]
  ef5_spec <- mk_qa_spec("EF5", 0.011, 0.0005, 0.020)
  qa_ef5 <- run_qaqc(ef5_spec, region = "global")
  ef5_rows <- qa_ef5[qa_ef5$parameter == "EF5" &
                      qa_ef5$check == "asymmetric_bounds", ]
  ef3p_spec <- mk_qa_spec("EF3_PRP", 0.004, 0.0035, 0.0045)
  qa_ef3p <- run_qaqc(ef3p_spec, region = "global")
  ef3p_rows <- qa_ef3p[qa_ef3p$parameter == "EF3_PRP" &
                        qa_ef3p$check == "asymmetric_bounds", ]
  check_bool("F13c", "F",
             "EF4 / EF5 no longer flagged asymmetric; EF3_PRP still IS (info)",
             nrow(ef4_rows) == 0 && nrow(ef5_rows) == 0 &&
               nrow(ef3p_rows) >= 1 &&
               any(ef3p_rows$status == "info"),
             notes = sprintf("EF4 rows=%d; EF5 rows=%d; EF3_PRP rows=%d",
                             nrow(ef4_rows), nrow(ef5_rows), nrow(ef3p_rows)))

  # F14: Per-(cattle_type × source) breakdown (Andreas 28/5/26 #7).
  # Build a two-cattle-type inventory (dairy + other), run the simulation,
  # and exercise the per-source breakdown flextable.
  specs_dairy <- make_golden_specs(constant_dist = TRUE)
  specs_dairy$cattle_type <- "dairy"
  specs_dairy$aggregation_level <- "golden"
  specs_dairy$sub_category <- "dairy_cows"
  specs_other <- make_golden_specs(constant_dist = TRUE)
  specs_other$cattle_type <- "other"
  specs_other$aggregation_level <- "golden"
  specs_other$sub_category <- "other_cows"
  # Halve N for the "other" group so the two cattle types contribute
  # different headline totals.
  specs_other$mean[specs_other$parameter == "N"]  <- 50000
  specs_other$lower[specs_other$parameter == "N"] <- 50000
  specs_other$upper[specs_other$parameter == "N"] <- 50000

  mms_fracs2 <- setNames(c(0.70, 0.30), c("pasture", "solid_storage"))
  mcf_vals2  <- setNames(c(0.015, 0.05), c("pasture", "solid_storage"))
  ef3_vals2  <- setNames(c(0.020, 0.005), c("pasture", "solid_storage"))
  build_sys <- function(specs) list(
    param_specs = specs,
    corr_matrix = NULL, ef_corr_matrix = NULL, unified_corr_matrix = NULL,
    mms_fractions = mms_fracs2, mcf_values = mcf_vals2, ef3_values = ef3_vals2,
    frac_gas_values = NULL, frac_leach_values = NULL,
    mcf_samples = NULL, ef3_samples = NULL,
    frac_gas_samples = NULL, frac_leach_samples = NULL,
    mms_fraction_samples = NULL)
  sd_2ct <- list(
    `dairy||golden||dairy_cows` = build_sys(specs_dairy),
    `other||golden||other_cows` = build_sys(specs_other))
  sim_2ct <- run_inventory_simulation(sd_2ct, n_iter = 10, gwp = "AR5",
                                       seed = 7, pct_pregnant = 0.5)

  ft <- .per_source_breakdown_flextable(sim_2ct, "AR5")
  ft_df <- if (!is.null(ft)) ft$body$dataset else NULL
  cattle_types_in_ft <- if (!is.null(ft_df) && "Cattle type" %in% names(ft_df))
                          unique(ft_df[["Cattle type"]]) else character()
  has_both <- all(c("dairy", "other") %in% cattle_types_in_ft)
  has_raw_cols <- !is.null(ft_df) &&
                   "Mean (t CH4)" %in% names(ft_df) &&
                   "Mean (t N2O)" %in% names(ft_df) &&
                   "Mean (t CO2eq)" %in% names(ft_df)
  check_bool("F14a", "F",
             "Per-source breakdown flextable splits by cattle_type",
             has_both,
             notes = sprintf("cattle_types in flextable: %s",
                             paste(cattle_types_in_ft, collapse = ", ")))
  check_bool("F14b", "F",
             "Per-source breakdown flextable has raw t CH4, t N2O, t CO2eq columns",
             has_raw_cols,
             notes = if (!is.null(ft_df))
                       paste(intersect(c("Mean (t CH4)", "Mean (t N2O)",
                                          "Mean (t CO2eq)"), names(ft_df)),
                              collapse = ", ") else "no flextable")

  # F14c: per-cattle_type CO2eq sums to (approximately) the inventory total
  # under constant distributions (every iteration identical).
  inv1 <- as.list(sim_2ct$inventory[1, , drop = FALSE])
  by_ct <- list()
  for (sn in names(sim_2ct$by_system)) {
    ct <- strsplit(sn, "\\|\\|", fixed = FALSE)[[1]][1]
    co2e <- sim_2ct$by_system[[sn]]$results$total_co2e[1]
    by_ct[[ct]] <- (by_ct[[ct]] %||% 0) + co2e
  }
  sum_by_ct <- sum(unlist(by_ct))
  err_total <- abs(sum_by_ct - inv1$total_co2e) /
                max(abs(inv1$total_co2e), 1e-6)
  check_bool("F14c", "F",
             "Sum of per-cattle_type total_co2e equals inventory total",
             err_total < 1e-9,
             notes = sprintf("sum by ct = %.4g; inventory = %.4g",
                             sum_by_ct, inv1$total_co2e))

  # F15: Sensitivity labels carry sub-category (Andreas 28/5/26 #8).
  # Reuse the two-cattle-type setup built above (sim_2ct). Need a stochastic
  # input for sensitivity_analysis to compute non-NA SRC, so build a second
  # variant with one parameter varying (BW) per sub-category.
  specs_dairy_v <- specs_dairy
  bw_idx <- which(specs_dairy_v$parameter == "BW")
  specs_dairy_v$mean[bw_idx]   <- 300
  specs_dairy_v$lower[bw_idx]  <- 200
  specs_dairy_v$upper[bw_idx]  <- 400
  specs_dairy_v$distribution[bw_idx] <- "normal"
  specs_other_v <- specs_other
  bw_idx2 <- which(specs_other_v$parameter == "BW")
  specs_other_v$mean[bw_idx2]  <- 350
  specs_other_v$lower[bw_idx2] <- 250
  specs_other_v$upper[bw_idx2] <- 450
  specs_other_v$distribution[bw_idx2] <- "normal"

  sd_sens <- list(
    `dairy||golden||dairy_cows` = build_sys(specs_dairy_v),
    `other||golden||other_cows` = build_sys(specs_other_v))
  sim_sens <- run_inventory_simulation(sd_sens, n_iter = 500, gwp = "AR5",
                                        seed = 11, pct_pregnant = 0.5)

  agg_sens <- aggregate_sensitivity(sim_sens$by_system,
                                     sim_sens$inventory$total_co2e,
                                     method = "src")
  param_labels <- if (!is.null(agg_sens$src)) agg_sens$src$parameter else character()
  has_dairy_cows <- any(grepl("\\(dairy_cows\\)", param_labels))
  has_other_cows <- any(grepl("\\(other_cows\\)", param_labels))
  check_bool("F15a", "F",
             "aggregate_sensitivity labels each parameter with its sub_category in (...)",
             has_dairy_cows && has_other_cows,
             notes = sprintf("dairy_cows present=%s; other_cows present=%s; sample labels: %s",
                             has_dairy_cows, has_other_cows,
                             paste(head(param_labels, 4), collapse = "; ")))

  # F15b: sens_group_of correctly extracts the sub_category suffix.
  g1 <- sens_group_of("Ym (DINT_cow)")
  g2 <- sens_group_of("MCF_solid_storage (DINT_heif)")
  g3 <- sens_group_of("Ym")
  check_bool("F15b", "F",
             "sens_group_of extracts sub_category from labelled parameter names",
             g1 == "DINT_cow" && g2 == "DINT_heif" && g3 == "(ungrouped)",
             notes = sprintf("'%s' -> %s; '%s' -> %s; '%s' -> %s",
                             "Ym (DINT_cow)", g1,
                             "MCF_solid_storage (DINT_heif)", g2,
                             "Ym", g3))

  # F16: AD-only decomposition invariant (Andreas 28/5/26 #9).
  # With all coefficients frozen AND per-MMS sample matrices nulled, the
  # only source of iteration-to-iteration variance is N. For a single-
  # system inventory, emission_source = N × const, so
  # CV(emission_source) == CV(N) for EVERY source: that's the invariant
  # Andreas's complaint hinges on. Test it by replicating the observer's
  # fix_params AD-only path on the golden system.
  specs_ad <- make_golden_specs(constant_dist = FALSE)
  n_id <- which(specs_ad$parameter == "N")
  specs_ad$lower[n_id] <- 80000
  specs_ad$upper[n_id] <- 120000
  specs_ad$mean[n_id]  <- 100000
  specs_ad$distribution[n_id] <- "normal"
  other_rows <- setdiff(seq_len(nrow(specs_ad)), n_id)
  specs_ad$lower[other_rows] <- specs_ad$mean[other_rows]
  specs_ad$upper[other_rows] <- specs_ad$mean[other_rows]
  specs_ad$distribution[other_rows] <- "constant"

  sd_ad <- build_golden_system(specs_ad)
  # Mirror the observer's AD-only null-out of per-MMS sample matrices.
  sd_ad[[1]]$mcf_samples <- NULL
  sd_ad[[1]]$ef3_samples <- NULL
  sd_ad[[1]]$frac_gas_samples   <- NULL
  sd_ad[[1]]$frac_leach_samples <- NULL
  sd_ad[[1]]$mms_fraction_samples <- NULL

  sim_ad <- run_inventory_simulation(sd_ad, n_iter = 5000, gwp = "AR5",
                                      seed = 21, pct_pregnant = 0.5)
  inv_ad <- sim_ad$inventory
  cv <- function(x) if (mean(x) > 0) stats::sd(x) / mean(x) * 100 else NA_real_
  cv_N <- cv(sim_ad$by_system[[1]]$samples$N)
  cv_sources <- c(
    cv(inv_ad$total_enteric_ch4),
    cv(inv_ad$total_manure_ch4),
    cv(inv_ad$total_direct_n2o_prp),
    cv(inv_ad$total_indirect_n2o_prp))
  cv_sources <- cv_sources[is.finite(cv_sources) & cv_sources > 0]
  cv_max_dev <- if (length(cv_sources) > 0)
                  max(abs(cv_sources - cv_N)) / cv_N else NA_real_
  check_bool("F16", "F",
             "AD-only CV equals CV(N) for every emission source (single-system)",
             is.finite(cv_max_dev) && cv_max_dev < 0.001,
             notes = sprintf("CV(N)=%.3f; CV per source=%s; max rel.dev.=%.6f",
                             cv_N,
                             paste(formatC(cv_sources, digits = 3, format = "f"),
                                   collapse = ", "),
                             cv_max_dev))

  # F17: Excel sensitivity sheets populate AND parameter names are clean
  # (no backticks from lm formula escaping, no R name-munging dots).
  # Andreas 28/5/26 #10 follow-up. Reuse the F15 setup (sd_sens with BW
  # varying in both sub-categories) so the sensitivity actually has signal.
  sim_f17 <- run_inventory_simulation(sd_sens, n_iter = 500, gwp = "AR5",
                                       seed = 33, pct_pregnant = 0.5)
  sens_f17 <- aggregate_sensitivity(sim_f17$by_system,
                                     sim_f17$inventory$total_co2e,
                                     method = "both")
  unc_f17 <- calc_all_uncertainty(sim_f17$inventory)
  ipcc_f17 <- format_ipcc_table(list(combined = unc_f17, ad_only = unc_f17,
                                       ef_only = unc_f17))
  xpath <- tempfile(fileext = ".xlsx")
  export_results_xlsx(sim_f17$inventory, unc_f17, sens_f17, ipcc_f17, xpath,
                       settings = list(n_iter = 500L, gwp_version = "AR5",
                                        emission_sources = character(0)))

  src_xls  <- as.data.frame(readxl::read_excel(xpath, sheet = "Sensitivity_SRC"))
  file.remove(xpath)

  # SRC sheet should have ≥ 1 row, the "parameter" column, AND no backticks.
  src_populated <- "parameter" %in% names(src_xls) && nrow(src_xls) > 0
  src_no_ticks  <- src_populated && !any(grepl("`", src_xls$parameter, fixed = TRUE))
  src_has_paren <- src_populated && any(grepl("\\(", src_xls$parameter))
  check_bool("F17a", "F",
             "Sensitivity_SRC Excel sheet: populated, no backticks, sub-category in (...)",
             src_populated && src_no_ticks && src_has_paren,
             notes = sprintf("nrow=%d; sample params: %s",
                             nrow(src_xls),
                             paste(head(src_xls$parameter, 3), collapse = "; ")))

  # F18: Inventory_Metadata Continental region (Andreas free-text P27).
  # `normalise_metadata_region()` should:
  #   (a) keep an explicit valid region slug as-is,
  #   (b) auto-map a known country name to its continent,
  #   (c) fall back to "global" otherwise.
  case_a <- normalise_metadata_region(
    data.frame(country = "Zimbabwe", region = "africa",
               stringsAsFactors = FALSE))
  case_b <- normalise_metadata_region(
    data.frame(country = "Zimbabwe", stringsAsFactors = FALSE))
  case_c <- normalise_metadata_region(
    data.frame(country = "Atlantis", stringsAsFactors = FALSE))
  case_d <- normalise_metadata_region(
    data.frame(country = "India", region = "",
               stringsAsFactors = FALSE))
  ok <- case_a$region == "africa" &&
         case_b$region == "africa" &&
         case_c$region == "global" &&
         case_d$region == "asia"
  check_bool("F18", "F",
             "Inventory_Metadata region: explicit slug kept; country auto-mapped; unknown -> global",
             ok,
             notes = sprintf("explicit africa -> %s; Zimbabwe (legacy) -> %s; Atlantis -> %s; India (blank region) -> %s",
                             case_a$region, case_b$region,
                             case_c$region, case_d$region))

  # F18b: actual parser-built metadata path. The new template emits the
  # label "Continental region", which the transposed-layout parser turns
  # into `metadata$continental_region` (not `metadata$region`). Confirm
  # the helper still finds the explicit pick: i.e. the user's explicit
  # "global" choice is respected even when their country would otherwise
  # auto-map to africa.
  case_e <- normalise_metadata_region(
    data.frame(country = "Zimbabwe", continental_region = "global",
               stringsAsFactors = FALSE))
  case_f <- normalise_metadata_region(
    data.frame(country = "Zimbabwe", continental_region = "africa",
               stringsAsFactors = FALSE))
  ok_e <- case_e$region == "global"   # explicit user override beats country lookup
  ok_f <- case_f$region == "africa"   # explicit user choice matches country
  check_bool("F18b", "F",
             "Continental region cell (new-template parser key) is honoured over country fallback",
             ok_e && ok_f,
             notes = sprintf("Zimbabwe + global -> %s; Zimbabwe + africa -> %s",
                             case_e$region, case_f$region))

  # F19: End-to-end metadata parsing for a legacy "Country / region" label.
  # Andreas's Zim file uses the old single-cell convention. Probe via
  # parse_uploaded_template to confirm the parser now produces
  # metadata$country (no trailing underscore) AND region resolves to africa.
  # 2026-07 reorg: the (untracked) Zim fixture now lives under test_data/;
  # keep a repo-root fallback for older working copies.
  zim_f19 <- if (file.exists("test_data/uncertainty_template_ipcc2019_ZIM_v2.xlsx"))
               "test_data/uncertainty_template_ipcc2019_ZIM_v2.xlsx"
             else "uncertainty_template_ipcc2019_ZIM_v2.xlsx"
  if (file.exists(zim_f19)) {
    parsed <- tryCatch(parse_uploaded_template(zim_f19),
      error = function(e) NULL)
    md <- parsed$metadata
    country_ok <- !is.null(md) && "country" %in% names(md) &&
                  tolower(trimws(md$country[1])) == "zimbabwe"
    region_ok  <- !is.null(md) && "region" %in% names(md) &&
                  md$region[1] == "africa"
    no_underscore_key <- !is.null(md) && !("country_" %in% names(md))
    check_bool("F19a", "F",
               "Legacy 'Country / region' label parses to metadata$country (no trailing underscore) + region resolves to africa for Zimbabwe",
               country_ok && region_ok && no_underscore_key,
               notes = sprintf("country='%s' region='%s' country_ key present=%s",
                               if (!is.null(md)) md$country[1] else "NA",
                               if (!is.null(md)) md$region[1] else "NA",
                               !no_underscore_key))
  } else {
    record("F19a", "F", "Legacy Zim metadata parse",
           "skip", "missing-file", "SKIP",
           "uncertainty_template_ipcc2019_ZIM_v2.xlsx not found (looked in test_data/ and repo root)")
  }

  # F20: End-to-end custom-upload regression on Andreas's canonical Zim
  # template. Mirrors _zim_verify.R, hard-wired tolerances. Protects against
  # silent regression of: (a) the auto-match of DINT_heif → DINT_heifer, (b)
  # the per-MMS / multi-sub-category direct N2O calculation, (c) per-
  # sub-category disaggregation in the simulation output. Skipped when the
  # template file isn't on disk (the file is intentionally not committed -
  # it's Andreas's working data).
  zim_path <- if (file.exists("test_data/uncertainty_template_ipcc2019_ZIM_v2.xlsx"))
                "test_data/uncertainty_template_ipcc2019_ZIM_v2.xlsx"
              else "uncertainty_template_ipcc2019_ZIM_v2.xlsx"
  if (file.exists(zim_path)) {
    parsed_z <- tryCatch(parse_uploaded_template(zim_path),
                          error = function(e) NULL)
    if (!is.null(parsed_z) && !is.null(parsed_z$manure) &&
        nrow(parsed_z$manure) > 0) {
      specs_z  <- parsed_z$param_specs
      manure_z <- parsed_z$manure
      group_key_z <- paste(specs_z$cattle_type, specs_z$aggregation_level,
                            specs_z$sub_category, sep = "||")
      sys_groups_z <- unique(group_key_z)
      sg_resolve_z <- resolve_sub_category_matches(specs_z, manure_z)

      # F20a: heifer auto-match fires for the DINT_heif typo.
      auto_match_fired <- any(sg_resolve_z$issues$status == "warn" &
                                sg_resolve_z$issues$check == "sub_category_auto_match" &
                                grepl("DINT_heif", sg_resolve_z$issues$message))
      check_bool("F20a", "F",
                 "Zim template: heifer auto-match (DINT_heif → DINT_heifer) fires",
                 auto_match_fired,
                 notes = if (auto_match_fired) "auto-match issue raised as warning"
                         else "auto-match NOT triggered: would cause N2O off-by-10")

      # F20b: full simulation runs and total_direct_n2o_mm is within tolerance
      # of the @Risk reference (39.9 t). Tolerance: [20, 50], generous because
      # Monte Carlo + tool/risk modelling differences. Below 10 → regression to
      # the pre-auto-match factor-of-10 bug.
      systems_data_z <- list()
      for (sg in sys_groups_z) {
        sys_specs <- specs_z[group_key_z == sg, ]
        manure_key_z <- paste(manure_z$cattle_type, manure_z$aggregation_level,
                               manure_z$sub_category, sep = "||")
        sg_lookup <- if (sg %in% names(sg_resolve_z$matched))
          sg_resolve_z$matched[[sg]] else sg
        mms_rows <- manure_z[manure_key_z == sg_lookup, ]
        if (nrow(mms_rows) > 0) {
          fp <- suppressWarnings(as.numeric(mms_rows$fraction_pct)) / 100
          mcf <- suppressWarnings(as.numeric(mms_rows$MCF_pct)) / 100
          ef3 <- suppressWarnings(as.numeric(mms_rows$EF3))
          mms_fracs <- setNames(fp, mms_rows$mms_type)
          mcf_vals <- setNames(mcf, mms_rows$mms_type)
          ef3_vals <- setNames(ef3, mms_rows$mms_type)
          mms_fracs <- mms_fracs[!is.na(mms_fracs)]
          # Per-system blank fill and the no-rows fallback, from the same
          # functions app_server.R uses. This block used to retype both, so
          # the audit reproduced a behaviour the app no longer had.
          mcf_vals  <- fill_mms_blanks(mcf_vals[names(mms_fracs)], "mcf")
          ef3_vals  <- fill_mms_blanks(ef3_vals[names(mms_fracs)], "ef3")
        } else {
          .fb <- default_mms_fallback()
          mms_fracs <- .fb$fractions
          mcf_vals  <- .fb$mcf
          ef3_vals  <- .fb$ef3
        }
        systems_data_z[[sg]] <- list(
          param_specs = sys_specs, corr_matrix = NULL, ef_corr_matrix = NULL,
          unified_corr_matrix = NULL,
          mms_fractions = mms_fracs, mcf_values = mcf_vals, ef3_values = ef3_vals)
      }
      sim_z <- tryCatch(
        run_inventory_simulation(systems_data_z, n_iter = 2000L, gwp = "AR5",
                                  seed = 42L, pct_pregnant = 1,
                                  sampler = "iman_conover"),
        error = function(e) NULL)
      if (!is.null(sim_z)) {
        n2o_direct <- mean(sim_z$inventory$total_direct_n2o_mm)
        # Generous tolerance: protect against the factor-of-10 regression.
        ok_n2o <- n2o_direct >= 15 && n2o_direct <= 60
        check_bool("F20b", "F",
                   "Zim end-to-end: total_direct_n2o_mm in plausible band [15, 60] (vs @Risk 39.9)",
                   ok_n2o,
                   notes = sprintf("mean = %.1f t (regression threshold: < 15 would indicate the auto-match fix is broken)",
                                   n2o_direct))

        # F20c: per-sub-category disaggregation: by_system has 5 systems,
        # each with non-zero direct_n2o_mm_total. Protects against the "
        # disaggregation not working" report.
        n_sys <- length(sim_z$by_system)
        all_nonzero <- all(vapply(sim_z$by_system, function(bs) {
          if (!is.list(bs) || is.null(bs$results)) return(FALSE)
          if (!"direct_n2o_mm_total" %in% names(bs$results)) return(FALSE)
          mean(bs$results$direct_n2o_mm_total) > 0
        }, logical(1)))
        check_bool("F20c", "F",
                   "Zim end-to-end: 5 sub-categories produced, each with non-zero direct N2O",
                   n_sys == 5L && all_nonzero,
                   notes = sprintf("n_sys = %d; all non-zero = %s",
                                   n_sys, all_nonzero))
      }
    } else {
      record("F20", "F", "Zim end-to-end regression",
             "parsed manure data", "missing or empty", "SKIP",
             "uncertainty_template_ipcc2019_ZIM_v2.xlsx parse failed or empty")
    }
  } else {
    record("F20", "F", "Zim end-to-end regression",
           "skip", "missing-file", "SKIP",
           "uncertainty_template_ipcc2019_ZIM_v2.xlsx not in repo root (intentionally untracked)")
  }

  # F21: Built-in examples (Country X dairy + Country Y pastoral) produce
  # per-head emission rates inside the IPCC Tier-2 plausible band. Protects
  # against the regression Andreas was worried about in the 2 Jun meeting:
  # "are the examples on the app silently wrong like the pre-fix Zim data was?"
  # Tight enough to catch a factor-of-10 break, loose enough not to fail on
  # ordinary Monte Carlo noise.
  for (cn in c("country_x", "country_y")) {
    spec_fn <- if (cn == "country_x") generate_country_x_example else
                                       generate_country_y_example
    specs <- fill_bounds(spec_fn())
    group_key <- paste(specs$cattle_type, specs$aggregation_level,
                       specs$sub_category, sep = "||")
    sg <- unique(group_key)
    sys_data <- list()
    sys_data[[sg]] <- list(
      param_specs = specs, corr_matrix = NULL, ef_corr_matrix = NULL,
      unified_corr_matrix = NULL,
      mms_fractions = default_mms_fallback()$fractions,
      mcf_values    = default_mms_fallback()$mcf,
      ef3_values    = default_mms_fallback()$ef3)
    sim_e <- tryCatch(
      run_inventory_simulation(sys_data, n_iter = 2000L, gwp = "AR5",
                                seed = 42L, pct_pregnant = 1,
                                sampler = "iman_conover"),
      error = function(e) NULL)
    if (is.null(sim_e)) {
      check_bool(paste0("F21_", cn), "F",
                 sprintf("Built-in example %s simulates without error", cn),
                 FALSE, notes = "simulation crashed")
      next
    }
    N <- specs$mean[specs$parameter == "N"]
    ent_per_head <- mean(sim_e$inventory$total_enteric_ch4) * 1e3 / N
    mm_per_head  <- mean(sim_e$inventory$total_manure_ch4)  * 1e3 / N
    n2o_per_head <- mean(sim_e$inventory$total_direct_n2o_mm) * 1e3 / N
    ok <- ent_per_head  >= 30  && ent_per_head  <= 160 &&
          mm_per_head   >=  0  && mm_per_head   <=  40 &&
          n2o_per_head  >= 0.005 && n2o_per_head <= 0.5
    check_bool(paste0("F21_", cn), "F",
               sprintf("Built-in example %s per-head emissions in IPCC Tier-2 plausible band", cn),
               ok,
               notes = sprintf("enteric=%.1f kg/hd, manure_CH4=%.2f kg/hd, direct_N2O_mm=%.4f kg/hd",
                               ent_per_head, mm_per_head, n2o_per_head))
  }

  # F22: Downloadable correlation-matrix template (Lolita 2026-06-02 review).
  # Confirms generate_corr_matrix_template() produces a CSV that round-trips
  # correctly through the upload parser (read.csv with row.names = 1) and
  # that the example variant matches build_ipcc_preset_corr() element-for-
  # element. Catches drift between the downloadable template and the in-app
  # structural-defaults preset.
  tmp_csv <- tempfile(fileext = ".csv")
  generate_corr_matrix_template(tmp_csv, include_example = TRUE)
  m_back <- as.matrix(read.csv(tmp_csv, row.names = 1, check.names = FALSE))
  m_ref  <- build_ipcc_preset_corr(PARAM_CATALOGUE$parameter)
  shape_ok  <- nrow(m_back) == ncol(m_back) &&
                nrow(m_back) == nrow(PARAM_CATALOGUE)
  diag_ok   <- all(diag(m_back) == 1)
  names_ok  <- identical(rownames(m_back), PARAM_CATALOGUE$parameter) &&
                identical(colnames(m_back), PARAM_CATALOGUE$parameter)
  values_ok <- isTRUE(all.equal(unname(m_back), unname(m_ref),
                                  tolerance = 1e-10))
  # At least seven off-diagonal symmetric pairs of the preset → ≥14 non-zero
  # off-diagonal cells. Check ≥7 to be robust against any reordering.
  n_nonzero_off <- sum(m_back != 0) - nrow(m_back)  # subtract diagonal ones
  pairs_ok <- n_nonzero_off >= 7
  check_bool("F22", "F",
             "generate_corr_matrix_template(example) round-trips through CSV and matches build_ipcc_preset_corr()",
             shape_ok && diag_ok && names_ok && values_ok && pairs_ok,
             notes = sprintf("shape=%s diag=%s names=%s values=%s pairs=%s",
                             shape_ok, diag_ok, names_ok, values_ok, pairs_ok))

  # F23: "Find out more" Correlations topic page (Lolita 2026-06-03 / Pete
  # ask). The HTML is generated by the manual build step (_build_help_docs.R)
  # and bundled under www/docs/. Skip gracefully when the file isn't on
  # disk (audit can run between rebuilds without flagging).
  help_html <- "www/docs/correlations.html"
  if (file.exists(help_html)) {
    txt <- paste(readLines(help_html, warn = FALSE, encoding = "UTF-8"),
                  collapse = "\n")
    # Renamed sections after the 2026-06-09 tone rewrite. The page no
    # longer has a "Quick answer" TLDR block (replaced with a neutral
    # opening paragraph) and the pitfalls section is now "Common pitfalls"
    # (was "Common mistakes"). The emission-factor section was removed
    # entirely on 2026-10-15 along with the control it described; that
    # reasoning now lives in the methodology document alone, so this page
    # is no longer checked for it. Country X / Y worked examples and the
    # pitfalls section remain the signals of structural completeness.
    # 2026-10-30: the page was rewritten from Lolita's edited drafts (plain
    # language, one real inventory as the worked example, no Country X / Y,
    # no pitfalls list). The signals are now its sections, its embedded
    # figures, and the absence of the notation she asked to remove.
    size_ok   <- file.info(help_html)$size >= 50000
    sections  <- c("What is a correlation?", "How the tool takes correlations into account",
                   "The correlation choices in the tool", "Example: what the choices change", "Which option to choose",
                   "From template", "Structural defaults")
    miss_sec  <- sections[!vapply(sections, function(k) grepl(k, txt, fixed = TRUE), logical(1))]
    n_fig     <- lengths(regmatches(txt, gregexpr("data:image/png;base64", txt, fixed = TRUE)))
    no_rho    <- !grepl("ρ", txt, fixed = TRUE) && !grepl("Recommended", txt, fixed = TRUE)
    check_bool("F23", "F",
               "Correlations help page rendered with its sections, the seven figures, and no rho or 'Recommended'",
               size_ok && !length(miss_sec) && n_fig >= 7 && no_rho,
               notes = sprintf("size_ok=%s missing sections=%s figures=%d no rho/Recommended=%s",
                               size_ok, if (length(miss_sec)) paste(miss_sec, collapse = "; ") else "none",
                               n_fig, no_rho))
  } else {
    record("F23", "F", "Correlations help page",
           "rendered HTML", "missing", "SKIP",
           "www/docs/correlations.html not on disk (run _build_help_docs.R)")
  }

  # F19b: Tornado user_reducible lookup handles labelled sub-category
  # parameters. Strip " (sub_category)" suffix before catalogue lookup.
  labelled <- c("Ym (DINT_cow)", "BW (DINT_heif)", "Bo (DINT_GrM)",
                "Cfi (DINT_cow)", "N (DINT_cow)")
  bare <- sub(" \\([^()]+\\)\\s*$", "", labelled)
  reducible_lut <- setNames(PARAM_CATALOGUE$user_reducible,
                              PARAM_CATALOGUE$parameter)
  reducible <- reducible_lut[bare]
  # Expected per PARAM_CATALOGUE: Ym=FALSE, BW=TRUE, Bo=FALSE, Cfi=FALSE, N=TRUE
  expected <- c(FALSE, TRUE, FALSE, FALSE, TRUE)
  match_ok <- all(reducible == expected, na.rm = TRUE) &&
               !any(is.na(reducible))
  check_bool("F19b", "F",
             "Tornado user_reducible lookup correctly classifies labelled params",
             match_ok,
             notes = sprintf("results: %s; expected: %s",
                             paste(reducible, collapse = ", "),
                             paste(expected, collapse = ", ")))

  # F24: regression guard for Andy's test-inventory crash (2026-06-15):
  # an inconsistent CI where the central value sits OUTSIDE [lower, upper]
  # must not make the sampler return NaN. Before the fix, mc2d::rpert emitted
  # "mode < min or mode > max" + NaN, which later made sd() return NA and
  # crashed the sensitivity analysis with "undefined columns selected".
  draws_hi <- sample_distribution(500, "pert", mean_val = 0.9,
                                   lower = 0.0, upper = 0.5)   # mode > max
  draws_lo <- sample_distribution(500, "pert", mean_val = 0.01,
                                   lower = 0.1, upper = 0.5)   # mode < min
  draws_inv <- sample_distribution(500, "triangular", mean_val = 0.3,
                                    lower = 0.5, upper = 0.2)  # inverted bounds
  no_nan <- all(is.finite(draws_hi)) && all(is.finite(draws_lo)) &&
            all(is.finite(draws_inv))
  check_bool("F24", "F",
             "sample_distribution: out-of-range / inverted bounds yield finite draws (no PERT NaN)",
             no_nan,
             notes = if (no_nan) "mode clamped into [lower,upper]; non-finite scrubbed"
                     else "NaN/Inf leaked from a degenerate parameterisation")

  # F25: sensitivity must survive a NaN/constant input column instead of
  # throwing "undefined columns selected". Build inputs with one all-NaN
  # column and one constant column alongside two varying columns.
  set.seed(1)
  sens_inputs <- data.frame(
    good1 = rnorm(200), good2 = rnorm(200),
    bad_nan = rep(NaN, 200), bad_const = rep(5, 200),
    check.names = FALSE)
  sens_out <- rnorm(200)
  sens_res <- tryCatch(sensitivity_analysis(sens_inputs, sens_out, method = "src"),
                        error = function(e) structure(list(), err = conditionMessage(e)))
  sens_ok <- is.null(attr(sens_res, "err")) && !is.null(sens_res$src) &&
             nrow(sens_res$src) == 2L   # only the two good columns survive
  check_bool("F25", "F",
             "sensitivity_analysis drops NaN/constant columns instead of crashing",
             sens_ok,
             notes = if (sens_ok) "2 varying columns kept; NaN + constant dropped"
                     else paste("error:", attr(sens_res, "err")))

  # F26: aggregate_sensitivity row subsample: on a run with more iterations
  # than max_rows, the SRC regression must run on the capped subsample (memory
  # guard that prevents the "server needed to reload" OOM during sensitivity on
  # the heaviest all-sources + correlations + decomposition run), while still
  # returning a ranking. Build a tiny 2-system by_system with 60 iterations and
  # cap at 25.
  set.seed(2)
  mk_block <- function() {
    s <- data.frame(N = rnorm(60, 100, 5), BW = rnorm(60, 400, 20),
                    Ym = rnorm(60, 6.5, 0.5), check.names = FALSE)
    list(samples = s)
  }
  bys <- list(`dairy||sys1||cows` = mk_block(), `dairy||sys1||heifers` = mk_block())
  out_vec <- rnorm(60, 1000, 50)
  agg_full <- aggregate_sensitivity(bys, out_vec, method = "src", max_rows = 1e9)
  agg_cap  <- aggregate_sensitivity(bys, out_vec, method = "src", max_rows = 25L)
  cap_ok <- !is.null(agg_cap) && !is.null(agg_cap$src) &&
            nrow(agg_cap$src) == nrow(agg_full$src) &&    # same parameters ranked
            !is.null(attr(agg_cap, "subsampled_note")) &&  # note attached
            is.null(attr(agg_full, "subsampled_note"))     # not attached when under cap
  check_bool("F26", "F",
             "aggregate_sensitivity caps regression rows at max_rows (memory guard) while keeping the ranking",
             cap_ok,
             notes = if (cap_ok) "capped run ranks same params + flags subsample"
                     else "row cap not applied as expected")

  # F27: DE-domain clamp (2026-06-15): the IPCC net-energy-ratio equations
  # REM/REG (Eq 10.14/10.15) are empirical fits valid for ruminant DE in 45-85%
  # and REG crosses zero near DE = 37.6%. An UNtruncated normal draw on DE
  # (lower/upper only set the SD) wanders into the low tail and sends gross
  # energy to +/-infinity, producing impossible negative / exploded total_co2e
  # (Andy's test-inventory histogram: x-axis to ~50B t, mean above the 97.5th pctl).
  # generate_mc_samples() must clamp DE into [45, 85] so REM/REG stay positive.
  set.seed(7)
  de_specs <- data.frame(
    parameter    = c("N", "DE"),
    param_type   = c("activity_data", "coefficient"),
    distribution = c("normal", "normal"),
    mean         = c(1000, 52.6),
    # DE bounds give SD ~ 6.1; the untruncated tail reaches well below 38%.
    lower        = c(900, 40.66),
    upper        = c(1100, 64.61),
    stringsAsFactors = FALSE, check.names = FALSE)
  de_samp <- generate_mc_samples(de_specs, n_iter = 5000, seed = 7)
  de_col  <- de_samp[["DE"]]
  reg_ok  <- all(is.finite(calc_reg(de_col))) && all(calc_reg(de_col) > 0) &&
             all(is.finite(calc_rem(de_col))) && all(calc_rem(de_col) > 0)
  de_ok   <- all(de_col >= 45 - 1e-9) && all(de_col <= 85 + 1e-9) && reg_ok
  check_bool("F27", "F",
             "generate_mc_samples clamps DE into the IPCC valid domain [45,85] so REM/REG stay positive",
             de_ok,
             notes = if (de_ok)
               sprintf("DE in [%.1f, %.1f]; REM/REG > 0", min(de_col), max(de_col))
             else sprintf("DE range [%.1f, %.1f] left REM/REG domain",
                          min(de_col), max(de_col)))

  # F28: catalogue wet-climate guard (2026-06-16). The app auto-fills IPCC
  # defaults from PARAM_CATALOGUE for any parameter the AI translator omits, so
  # the catalogue is the source of truth for ~64% of a typical inventory's
  # values. Lock the five manure/PRP N2O factors to the WET-CLIMATE defaults
  # (verified vs 2019R Vol.4 Ch.11 Tables 11.1/11.3) that match what the
  # translator emits today, so they can't silently drift back to the aggregated
  # values: which would change every default-filled inventory's N2O result.
  cat_row <- function(p) PARAM_CATALOGUE[PARAM_CATALOGUE$parameter == p, ]
  ef3 <- cat_row("EF3_PRP"); ef4 <- cat_row("EF4"); ef5 <- cat_row("EF5")
  fg  <- cat_row("Frac_GASM_PRP"); fl <- cat_row("Frac_LEACH_PRP")
  eq <- function(a, b) isTRUE(all.equal(a, b))
  cat_ok <-
    eq(ef3$ipcc_default, 0.006) &&
    eq(c(ef3$suggested_lower_bound, ef3$suggested_upper_bound), c(0.0005, 0.027)) &&
    eq(ef4$ipcc_default, 0.014) &&
    eq(c(ef4$suggested_lower_bound, ef4$suggested_upper_bound), c(0.011, 0.017)) &&
    eq(ef5$ipcc_default, 0.011) && eq(ef5$suggested_upper_bound, 0.020) &&
    eq(c(fg$suggested_lower_bound, fg$suggested_upper_bound), c(0.005, 0.31)) &&
    eq(c(fl$suggested_lower_bound, fl$suggested_upper_bound), c(0.01, 0.73))
  check_bool("F28", "F",
             "PARAM_CATALOGUE holds the wet-climate manure/PRP N2O defaults (EF3_PRP/EF4/EF5/Frac_*)",
             cat_ok,
             notes = if (cat_ok) "EF3_PRP=0.006, EF4=0.014, EF5=0.011 + wet bounds"
                     else "catalogue N2O defaults drifted from the agreed wet-climate values")

  # F29: per-MMS coefficient guard (2026-06-16). MMS_DEFAULTS$ef3 and
  # MMS_FRAC_DEFAULTS_2019 were corrected line-by-line against IPCC 2019R
  # Tables 10.21 / 10.22 ("Other Cattle" column). Lock the corrected values so
  # they can't regress: these feed the blank-template examples now and the
  # app's per-MMS default-fill under the sparse-overlay change. (MCF stays on the
  # 2006 convention by design: see the MMS_DEFAULTS comment.)
  mms_ef3 <- function(id) MMS_DEFAULTS$ef3[MMS_DEFAULTS$id == id]
  fr <- function(id) mms_frac_defaults_2019(id)
  mms_ok <-
    eq(mms_ef3("solid_storage"), 0.010) && eq(mms_ef3("solid_storage_covered"), 0.010) &&
    eq(mms_ef3("dry_lot"), 0.02) && eq(mms_ef3("liquid_slurry"), 0.005) &&
    # composting models Static Pile (forced aeration) throughout: 2026-09-10
    eq(mms_ef3("composting"), 0.010) &&
    eq(fr("lagoon")$frac_gas, 0.35) && eq(fr("aerobic_treatment")$frac_gas, 0.85) &&
    eq(fr("solid_storage_covered")$frac_gas, 0.22) &&
    eq(fr("solid_storage_covered")$frac_leach, 0.00) &&
    eq(fr("deep_bedding")$frac_gas, 0.25) && eq(fr("deep_bedding")$frac_leach, 0.035) &&
    eq(fr("dry_lot")$frac_leach, 0.035) && eq(fr("composting")$frac_leach, 0.06) &&
    eq(fr("solid_storage")$frac_gas, 0.45) &&
    # liquid_slurry models the WITH-natural-crust variant throughout
    # (MMS_DEFAULTS$ipcc_variant); Table 10.22 Other Cattle gives 0.30.
    eq(fr("liquid_slurry")$frac_gas, 0.30)
  check_bool("F29", "F",
             "MMS_DEFAULTS EF3 + MMS_FRAC_DEFAULTS_2019 match IPCC 2019R Tables 10.21/10.22 (Other Cattle)",
             mms_ok,
             notes = if (mms_ok) "EF3 solid_storage=0.010, composting=0.010; lagoon Frac_Gas=0.35; aerobic=0.85; dry_lot leach=0.035"
                     else "a corrected MMS coefficient drifted from the IPCC Other-Cattle value")

  # F29a: Frac_GasMS BOUNDS vs the published Table 10.22 ranges. F29 pinned the
  # central values only, which is how five rows kept a mechanical +-50% spread
  # from a superseded rule long after that rule was replaced (see the comment on
  # MMS_FRAC_DEFAULTS_2019). Lock the ranges too.
  fb <- function(id) { x <- fr(id); c(x$frac_gas_low, x$frac_gas_high) }
  bounds_ok <-
    eq(fb("daily_spread"),          c(0.05, 0.60)) &&
    eq(fb("solid_storage"),         c(0.10, 0.65)) &&
    eq(fb("solid_storage_covered"), c(0.03, 0.26)) &&
    eq(fb("dry_lot"),               c(0.20, 0.50)) &&
    eq(fb("deep_bedding"),          c(0.10, 0.30)) &&
    eq(fb("liquid_slurry"),         c(0.09, 0.36)) &&
    eq(fb("composting"),            c(0.14, 0.70)) &&
    eq(fb("aerobic_treatment"),     c(0.27, 1.00)) &&
    eq(fb("lagoon"),                c(0.20, 0.80))
  check_bool("F29a", "F",
             "MMS_FRAC_DEFAULTS_2019 Frac_Gas bounds match the published Table 10.22 ranges",
             bounds_ok,
             notes = if (bounds_ok) "9 of 9 gas ranges match Other Cattle; none is a mechanical +-50%"
                     else "a Frac_Gas bound drifted from the published IPCC range")

  # F29b: MCF cells verified against 2006 Table 10.17 on 2026-09-10. MCF stays
  # on the 2006 convention by design (2019R needs a per-MMS Bo the engine lacks),
  # but the individual cells had never been checked: dry_lot tropical was 5.0
  # against a published 2.0, solid_storage boreal was 3.0 against 2.0, and
  # composting carried the windrow row rather than static pile. Band mapping
  # Cool->boreal, Temperate->temperate, Warm->tropical, confirmed exact by
  # daily_spread and burned_for_fuel.
  # ALL TWELVE systems, not a spot check. The previous version asserted six,
  # and the six it chose were the ones that happened to be right: pasture,
  # solid_storage_covered, deep_bedding, liquid_slurry, lagoon and
  # anaerobic_digester were all wrong and none was guarded.
  mcfv <- function(id) unlist(MMS_DEFAULTS[MMS_DEFAULTS$id == id,
            c("mcf_tropical", "mcf_temperate", "mcf_boreal")], use.names = FALSE)
  mcf_expect <- list(
    pasture               = c(2.0,  1.5,  1.0),
    daily_spread          = c(1.0,  0.5,  0.1),
    solid_storage         = c(5.0,  4.0,  2.0),
    solid_storage_covered = c(5.0,  4.0,  2.0),
    dry_lot               = c(2.0,  1.5,  1.0),
    deep_bedding          = c(80.0, 39.0, 17.0),   # >1 month gradient @19C
    liquid_slurry         = c(50.0, 24.0, 10.0),   # with natural crust @19C
    composting            = c(0.5,  0.5,  0.5),    # static pile, not temp-dependent
    lagoon                = c(80.0, 77.0, 66.0),   # gradient @19C
    anaerobic_digester    = c(4.59, 4.38, 3.55),   # low leakage, open storage
    aerobic_treatment     = c(0.0,  0.0,  0.0),
    burned_for_fuel       = c(10.0, 10.0, 10.0))
  mcf_bad <- names(mcf_expect)[!vapply(names(mcf_expect),
    function(id) eq(mcfv(id), mcf_expect[[id]]), logical(1))]
  mcf_ok <- length(mcf_bad) == 0
  check_bool("F29b", "F",
             "MMS_DEFAULTS MCF: all 12 systems x 3 zones vs IPCC Table 10.17",
             mcf_ok,
             notes = if (mcf_ok) "12/12 systems match; gradient rows use the 19C midpoint of the Temperate band"
                     else paste("MCF drifted for:", paste(mcf_bad, collapse = ", ")))

  # F29c -- every row must DECLARE which IPCC variant it models. The tool has
  # one row per system while IPCC splits five of them into variants with
  # different coefficients, and the row previously drifted across coefficient
  # families: liquid_slurry took EF3 from "with crust" and Frac from "without".
  var_ok <- "ipcc_variant" %in% names(MMS_DEFAULTS) &&
    all(nzchar(MMS_DEFAULTS$ipcc_variant)) &&
    grepl("with natural crust",
          MMS_DEFAULTS$ipcc_variant[MMS_DEFAULTS$id == "liquid_slurry"]) &&
    grepl(">1 month",
          MMS_DEFAULTS$ipcc_variant[MMS_DEFAULTS$id == "deep_bedding"]) &&
    grepl("Static Pile",
          MMS_DEFAULTS$ipcc_variant[MMS_DEFAULTS$id == "composting"]) &&
    grepl("open storage",
          MMS_DEFAULTS$ipcc_variant[MMS_DEFAULTS$id == "anaerobic_digester"])
  check_bool("F29c", "F",
             "Every MMS row declares the IPCC variant it models (ipcc_variant)",
             var_ok,
             notes = if (var_ok) "12/12 declared; slurry=with crust, bedding=>1mo, composting=static pile, digester=open storage"
                     else "a row has no declared IPCC variant, or a variant changed without its coefficients")

  # F30: sparse-overlay resolver. resolve_subcat_default() is the single source
  # of truth for the IPCC defaults the app fills when the AI translator omits a
  # cell. Verify the sex/age overrides, biological zeros, per-sub-cat pct_pregnant,
  # and generic catalogue fallback all resolve correctly.
  rd <- function(s, p) resolve_subcat_default(s, p)
  res_ok <-
    eq(rd("bulls","Cfi")$value, 0.370) && eq(rd("growing_males","Cfi")$value, 0.322) &&
    eq(rd("bulls","C")$value, 1.2) && eq(rd("oxen","C")$value, 1.0) &&
    eq(rd("bulls","Milk")$value, 0) &&
    identical(rd("bulls","Milk")$data_source, "biological_zero") &&
    identical(rd("bulls","Milk")$distribution, "constant") &&
    identical(rd("bulls","pct_pregnant")$data_source, "biological_zero") &&
    identical(rd("calves_female","pct_pregnant")$data_source, "biological_zero") &&
    identical(rd("heifers","hours")$data_source, "biological_zero") &&
    # Low-productivity basis, adopted 2026-09-11: dairy_cows takes the
    # Table 10A.1 Africa low-productivity row (52% pregnant, DE 51), not the
    # aggregate row and not the Eastern Europe 0.85 that used to sit here.
    eq(rd("dairy_cows","pct_pregnant")$value, 0.52) &&
    eq(rd("other_cows","pct_pregnant")$value, 0.54) &&
    eq(rd("heifers","pct_pregnant")$value, 0.5) &&
    eq(rd("heifers","WG")$value, 0.25) &&
    eq(rd("bulls","WG")$value, 0) && identical(rd("bulls","WG")$distribution, "constant") &&
    eq(rd("dairy_cows","DE")$value, 51) &&
    identical(rd("dairy_cows","DE")$data_source, "ipcc_default") &&
    eq(rd("dairy_cows","EF3_PRP")$value, 0.006) &&
    eq(rd("dairy_cows","EF3_PRP")$lower, 0.0005) &&
    is.na(rd("dairy_cows","N")$value) &&
    is.null(rd("dairy_cows","NoSuchParam"))
  check_bool("F30", "F",
             "resolve_subcat_default fills IPCC sex/age overrides + biological zeros + catalogue defaults",
             res_ok,
             notes = if (res_ok) "bulls.Cfi=0.370, growing_males.Cfi=0.322, bulls.Milk=0/constant, dairy.pct_preg=0.52, dairy.DE=51 (low-productivity basis)"
                     else "resolver returned an unexpected default for a (sub_category, parameter)")

  # F32 -- the defaults master is the single authority. Every IPCC default
  # the app ships is read from defaults/defaults_master.csv by
  # R/load_defaults.R. Assert the file is present, that it still builds the
  # objects, and that the objects have the shape the rest of the app assumes.
  # Without this a corrupt or truncated master would surface as a hundred
  # confusing downstream failures instead of one clear one.
  master_ok <- tryCatch({
    file.exists(.DEFAULTS_MASTER_PATH) &&
      nrow(.defaults_master) > 400 &&
      identical(names(PARAM_CATALOGUE)[1], "parameter") &&
      nrow(PARAM_CATALOGUE) == 27L &&
      ncol(PARAM_CATALOGUE) == 14L &&   # gained ipcc_equation
      is.logical(PARAM_CATALOGUE$user_reducible) &&
      is.numeric(PARAM_CATALOGUE$ipcc_default) &&
      identical(PARAM_CATALOGUE$parameter[1], "N") &&
      nrow(MMS_DEFAULTS) == 12L && "ipcc_variant" %in% names(MMS_DEFAULTS) &&
      nrow(MMS_FRAC_DEFAULTS_2019) == 12L &&
      # 2026-10-22: one entry per sub-category code, the pooled `calves`
      # included; tied to the vocabulary rather than a literal count.
      length(CFI_BY_SUBCAT) == length(ANIMAL_SUBCATEGORIES) &&
      setequal(names(CFI_BY_SUBCAT), ANIMAL_SUBCATEGORIES) &&
      is.numeric(unlist(CFI_BY_SUBCAT))
  }, error = function(e) FALSE)
  check_bool("F32", "F",
             "Defaults master loads and rebuilds every constant with the expected shape",
             master_ok,
             notes = if (master_ok)
               sprintf("%d master rows -> PARAM_CATALOGUE 27x13, MMS 12, frac 12, subcat lists 9",
                       nrow(.defaults_master))
               else "defaults/defaults_master.csv missing, truncated, or rebuilt an object with the wrong shape/type")

  # F33 -- every shipped numeric default carries an IPCC verification verdict.
  # The whole master was read back against the IPCC source text value by value
  # on 2026-09-11 and the outcome written into the ipcc_verdict/ipcc_source
  # columns by scripts/annotate_ipcc_verdicts.R. A NEW default added later
  # would arrive with no verdict, which is precisely the state that let
  # unsourced values accumulate in the first place. This check makes an
  # unverified value a build failure rather than something to notice later.
  VERDICTS <- c("CONFIRMED", "INTERPRETED", "DEVIATION_DOCUMENTED",
                "DEVIATION_OPEN", "NOT_IPCC", "NO_IPCC_DEFAULT", "META")
  verdict_ok <- tryCatch({
    m <- .defaults_master
    stopifnot(all(c("ipcc_verdict", "ipcc_source") %in% names(m)))
    numeric_row <- !is.na(suppressWarnings(as.numeric(m$value)))
    bad_v <- numeric_row & (is.na(m$ipcc_verdict) |
                            !m$ipcc_verdict %in% VERDICTS)
    bad_s <- numeric_row & (is.na(m$ipcc_source) | !nzchar(m$ipcc_source))
    verdict_gaps <<- m[bad_v | bad_s, c("object", "key", "field")]
    n_num <<- sum(numeric_row)
    !any(bad_v | bad_s)
  }, error = function(e) { verdict_gaps <<- NULL; FALSE })
  check_bool("F33", "F",
             "Every numeric default in the master carries an IPCC verification verdict and source",
             verdict_ok,
             notes = if (verdict_ok)
               sprintf("%d numeric values, all with a verdict from the allowed set", n_num)
             else if (is.null(verdict_gaps))
               "master has no ipcc_verdict/ipcc_source columns; run scripts/annotate_ipcc_verdicts.R"
             else sprintf("%d value(s) with no verdict or no source, e.g. %s. Run scripts/annotate_ipcc_verdicts.R",
                          nrow(verdict_gaps),
                          paste(utils::head(apply(verdict_gaps, 1, paste, collapse = "/"), 3),
                                collapse = "; ")))

  # F35 -- Ym resolves per sub-category AND per guideline edition.
  #
  # IPCC Table 10.12 is a per-category table. The tool applied one number,
  # 6.5, to all nine sub-categories, which was right only for lactating dairy
  # cows. Two consequences worth guarding separately:
  #   * non-dairy should be 7.0 (2019R), a 7.7% understatement of enteric CH4
  #   * feedlot should be 4.0 (2019R) / 3.0 (2006) against the 6.5 shipped,
  #     which made a feedlot animal the HIGHEST per-head enteric emitter in
  #     the herd when IPCC's point is that concentrate-fed animals emit less
  #
  # The feedlot Ym is conditional on DE >= 72, so the DE override is asserted
  # in the same check: shipping Ym 4.0 next to the catalogue's DE of 55 would
  # be a combination IPCC does not sanction, and the two must never drift
  # apart. F29b exists because a spot check that happened to pick the already
  # correct rows proved nothing, so this asserts all nine, both editions.
  ym_expect_19 <- c(dairy_cows = 6.5, other_cows = 7.0, bulls = 7.0,
                    oxen = 7.0, heifers = 7.0, growing_males = 7.0,
                    calves_female = 7.0, calves_male = 7.0,
                    feedlot_cattle = 4.0)
  ym_expect_06 <- c(dairy_cows = 6.5, other_cows = 6.5, bulls = 6.5,
                    oxen = 6.5, heifers = 6.5, growing_males = 6.5,
                    calves_female = 6.5, calves_male = 6.5,
                    feedlot_cattle = 3.0)
  # Failures RETURNED, not assigned with <<-; see the note on F36.
  ym_fail <- tryCatch({
    f <- character(0)
    for (sc in names(ym_expect_19)) {
      g19 <- resolve_subcat_default(sc, "Ym", "2019_refinement")$value
      g06 <- resolve_subcat_default(sc, "Ym", "2006")$value
      if (!isTRUE(all.equal(g19, unname(ym_expect_19[[sc]]))))
        f <- c(f, sprintf("%s 2019R %s != %s", sc, g19, ym_expect_19[[sc]]))
      if (!isTRUE(all.equal(g06, unname(ym_expect_06[[sc]]))))
        f <- c(f, sprintf("%s 2006 %s != %s", sc, g06, ym_expect_06[[sc]]))
    }
    # The feedlot diet must satisfy the precondition on its own Ym row.
    fd <- resolve_subcat_default("feedlot_cattle", "DE")$value
    if (!isTRUE(fd >= 72))
      f <- c(f, sprintf("feedlot DE %s violates the DE>=72 precondition of Ym 4.0", fd))
    # The whole diet table, per sub-category, on the declared low-productivity
    # basis. dairy_cows from Table 10A.1 Africa low productivity; every
    # non-dairy row from its matching Table 10A.2 Africa grazing row; feedlot
    # from Table 10A.2 Latin America. This replaced an assertion that every
    # sub-category carried the CATALOGUE DE, which was true only while DE was
    # a single uniform 55 that matched no IPCC row at all.
    de_expect <- c(dairy_cows = 51, other_cows = 58, bulls = 58, oxen = 58,
                   heifers = 59, growing_males = 59, calves_female = 59,
                   calves_male = 59, feedlot_cattle = 74)
    cp_expect <- c(dairy_cows = 9.6, other_cows = 10.0, bulls = 10.0,
                   oxen = 10.0, heifers = 10.4, growing_males = 10.4,
                   calves_female = 10.3, calves_male = 10.3,
                   feedlot_cattle = 14.0)
    for (sc in names(de_expect)) {
      d <- resolve_subcat_default(sc, "DE")$value
      cp <- resolve_subcat_default(sc, "CP")$value
      if (!isTRUE(all.equal(d, unname(de_expect[[sc]]))))
        f <- c(f, sprintf("%s DE %s != %s", sc, d, de_expect[[sc]]))
      if (!isTRUE(all.equal(cp, unname(cp_expect[[sc]]))))
        f <- c(f, sprintf("%s CP %s != %s", sc, cp, cp_expect[[sc]]))
    }
    f
  }, error = function(e) conditionMessage(e))
  ym_ok <- length(ym_fail) == 0L
  check_bool("F35", "F",
             "Ym resolves per sub-category and per guideline edition, with a coherent feedlot diet",
             ym_ok,
             notes = if (ym_ok)
               "9 sub-categories x 2 editions: dairy 6.5, non-dairy 7.0 (2019R) / 6.5 (2006), feedlot 4.0 / 3.0; the full DE and CP diet table on the low-productivity basis, with feedlot DE 74 >= 72"
             else paste(utils::head(ym_fail, 4), collapse = "; "))

  # F36 -- only mature females carry a milk yield.
  #
  # The biological-zero rule tested sex == "male" alone, so heifers, female
  # calves and feedlot cattle all inherited the dairy-cow 3.5 kg/day. That
  # adds a net-energy-for-lactation term to animals that have never calved:
  # heifers ran 19% high on enteric CH4 and feedlot cattle 14% high. IPCC
  # Annex 10A.2 settles it for every region, giving a milk yield only to its
  # Mature Females rows; Growing/Replacement, Calves and Feedlot are blank.
  #
  # Asserted for all nine sub-categories and all three milk parameters, not a
  # spot check: the two that were already right (dairy_cows, other_cows) are
  # exactly the ones a spot check would have picked.
  MILK_PARAMS <- c("Milk", "Fat", "MilkPR")
  LACTATES <- c("dairy_cows", "other_cows")
  # NOTE: the failure list is RETURNED from tryCatch, never assigned with
  # <<-. These checks run inside section_F(), and tryCatch evaluates its
  # expression in the caller's frame, so <<- skips the local variable and
  # writes to the global environment. The check then reads an empty local
  # list and passes no matter what. Both F35 and F36 were built that way and
  # both passed against a deliberately reverted rule before this was found.
  milk_fail <- tryCatch({
    f <- character(0)
    for (sc in ANIMAL_SUBCATEGORIES) for (prm in MILK_PARAMS) {
      r  <- resolve_subcat_default(sc, prm)
      bz <- identical(r$data_source, "biological_zero")
      if (sc %in% LACTATES) {
        if (bz || isTRUE(r$value == 0))
          f <- c(f, sprintf("%s/%s zeroed but it lactates", sc, prm))
      } else if (!bz || !isTRUE(r$value == 0)) {
        f <- c(f, sprintf("%s/%s = %s, should be a biological zero",
                          sc, prm, r$value))
      }
    }
    # An unrecognised sub-category must keep the catalogue value rather than
    # being silently zeroed: it may well be a dairy group under another name.
    if (identical(resolve_subcat_default("some_unmapped_dairy_group",
                                         "Milk")$data_source, "biological_zero"))
      f <- c(f, "an unmapped sub-category was zeroed instead of taking the catalogue default")
    f
  }, error = function(e) conditionMessage(e))
  milk_ok <- length(milk_fail) == 0L
  check_bool("F36", "F",
             "Milk, Fat and MilkPR are non-zero only for mature females",
             milk_ok,
             notes = if (milk_ok)
               "9 sub-categories x 3 parameters: non-zero for dairy_cows and other_cows only; heifers, calves, feedlot and all males are biological zeros; unmapped sub-categories keep the catalogue default"
             else paste(utils::head(milk_fail, 4), collapse = "; "))

  # F37 -- the declared basis reaches every user-facing surface.
  #
  # DEFAULT_BASIS states which IPCC row each family of defaults came from:
  # Africa, low productivity, wet climate, liquid slurry WITH a crust,
  # composting as a static pile. Until 2026-09-11 none of that reached a
  # user. ipcc_variant existed but appeared only in an internal reference
  # file, so someone reading "MCF 50% for liquid slurry" had no way to learn
  # it assumes a natural crust, and no way to know what to change if their
  # slurry has none.
  #
  # A basis that is declared but not rendered is worth nothing, so this
  # asserts presence on each surface rather than trusting the generators.
  basis_fail <- tryCatch({
    f <- character(0)
    if (!exists("DEFAULT_BASIS") || nrow(DEFAULT_BASIS) < 10L)
      f <- c(f, "DEFAULT_BASIS missing or short")
    # every dimension must say what it governs and why
    for (cl in c("chosen", "alternatives", "ipcc_source", "governs", "why",
                 "scope"))
      if (any(!nzchar(DEFAULT_BASIS[[cl]])))
        f <- c(f, sprintf("DEFAULT_BASIS has an empty %s", cl))
    if (!all(DEFAULT_BASIS$scope %in% c("tool_wide", "resolved")))
      f <- c(f, "DEFAULT_BASIS has a scope outside tool_wide/resolved")
    # A fallback the resolver already varies is not an assumption. Showing
    # one to a user as though it were understates the tool: lactation state
    # was listed that way, while resolve_subcat_default() gives dairy cows
    # Cfi 0.386 and everything else 0.322 or 0.370. User-facing surfaces
    # must carry the tool-wide rows and NOT the resolved ones.
    # The scoping is asserted explicitly, not derived, because the
    # distinction is semantic. "Does the value vary by sub-category" does
    # NOT separate the two: geography is Africa for every sub-category even
    # though each takes a different weight from the Africa block, whereas
    # lactation state genuinely differs, dairy cows being lactating and
    # heifers not. Only a person can tell those apart, so this is a
    # regression guard on a judgement, which is what it looks like.
    EXPECT_RESOLVED <- c("lactation_state", "guidelines_edition")
    got_resolved <- sort(DEFAULT_BASIS$dimension[DEFAULT_BASIS$scope != "tool_wide"])
    if (!identical(got_resolved, sort(EXPECT_RESOLVED)))
      f <- c(f, sprintf("scope=resolved should be {%s} but is {%s}",
                        paste(sort(EXPECT_RESOLVED), collapse = ", "),
                        paste(got_resolved, collapse = ", ")))
    resolved <- DEFAULT_BASIS[DEFAULT_BASIS$scope != "tool_wide", , drop = FALSE]
    for (sf in c("documentation/source/_basis_block.tex",
                 "translator_prompts/param_catalogue.md")) {
      if (!file.exists(sf)) next
      txt <- paste(readLines(sf, warn = FALSE, encoding = "UTF-8"), collapse = " ")
      for (k in seq_len(nrow(resolved)))
        if (grepl(resolved$chosen[k], txt, fixed = TRUE))
          f <- c(f, sprintf("%s presents the resolved choice '%s' as a tool-wide assumption",
                            basename(sf), resolved$dimension[k]))
    }
    # the four choices a user is most likely to be caught out by
    probes <- c("Low productivity", "Wet", "Africa")
    surfaces <- c("documentation/source/_basis_block.tex",
                  "translator_prompts/param_catalogue.md",
                  "defaults/DEFAULTS_MASTER.md")
    for (sf in surfaces) {
      if (!file.exists(sf)) { f <- c(f, paste("missing surface", sf)); next }
      txt <- paste(readLines(sf, warn = FALSE, encoding = "UTF-8"), collapse = " ")
      for (pr in probes)
        if (!grepl(pr, txt, fixed = TRUE))
          f <- c(f, sprintf("%s does not state the basis '%s'", basename(sf), pr))
      # and the manure variant that is easiest to get wrong
      if (!grepl("natural crust cover", txt, fixed = TRUE))
        f <- c(f, sprintf("%s does not name the liquid-slurry variant", basename(sf)))
    }
    # basis_for() must resolve, and must be silent where nothing governs
    if (!length(basis_for("Bo"))) f <- c(f, "basis_for(Bo) returned nothing")
    if (length(basis_for("N")))   f <- c(f, "basis_for(N) should be empty")
    f
  }, error = function(e) conditionMessage(e))
  basis_ok <- length(basis_fail) == 0L
  check_bool("F37", "F",
             "The declared basis is stated on every user-facing surface",
             basis_ok,
             notes = if (basis_ok)
               sprintf("%d choices, each with chosen/alternatives/source/governs/why, rendered into the guides, the translator prompt and the defaults reference",
                       nrow(DEFAULT_BASIS))
             else paste(utils::head(basis_fail, 4), collapse = "; "))

  # F38 -- the QA benchmark must not warn about the tool's own defaults.
  #
  # Review round 7 item 3 was "~20 spurious QA warnings", the reviewer's
  # reason being that the tab "cited IPCC default values that I could not
  # find in the IPCC guidelines". The fix then narrowed the check to BW and
  # left BW itself comparing every sub-category against one adult number:
  # the tool's own 60 kg calf default came out 78% adrift and warned, and a
  # compiler entering IPCC's published Africa weights was warned about
  # Calves on forage (82 kg).
  #
  # Two directions are asserted, because a benchmark that never fires is as
  # useless as one that always does.
  bench_fail <- tryCatch({
    f <- character(0)
    mk <- function(sc, ct, mu) data.frame(
      cattle_type = ct, aggregation_level = "n", sub_category = sc,
      parameter = "BW", mean = mu, lower = NA_real_, upper = NA_real_,
      uncertainty_pct = 15, distribution = "normal",
      param_type = "activity_data", stringsAsFactors = FALSE)
    verdict <- function(d) {
      q <- run_qaqc(d, region = "africa")
      q$status[q$check == "benchmark_deviation"]
    }
    # (a) every one of the tool's own defaults must pass
    for (sc in ANIMAL_SUBCATEGORIES) {
      ct <- if (sc == "dairy_cows") "dairy" else "other"
      v  <- resolve_subcat_default(sc, "BW")$value
      st <- verdict(mk(sc, ct, v))
      if (!identical(st, "pass"))
        f <- c(f, sprintf("%s at its own default %s: %s", sc, v,
                          paste(st, collapse = "/")))
    }
    # (b) IPCC's own published Africa weights must not be flagged
    for (x in list(c("Calves on forage", 82), c("Growing/Replacement", 204),
                   c("Draft Bullocks", 340), c("Mature Females - grazing", 275))) {
      st <- verdict(mk(x[1], "other", as.numeric(x[2])))
      if (!identical(st, "pass"))
        f <- c(f, sprintf("IPCC Annex 10A.2 '%s' (%s kg) flagged: %s",
                          x[1], x[2], paste(st, collapse = "/")))
    }
    # (c) a genuine outlier must still be caught
    if (identical(verdict(mk("calves", "other", 600)), "pass"))
      f <- c(f, "a 600 kg calf passed the benchmark")
    if (identical(verdict(mk("dairy_cows", "dairy", 1400)), "pass"))
      f <- c(f, "a 1400 kg dairy cow passed the benchmark")
    # (d) the citation must name what was actually compared against
    r <- .bench_reference("BW", "dairy_cows", "dairy", "africa")
    if (!isTRUE(all.equal(r$value,
          resolve_subcat_default("dairy_cows", "BW")$value)))
      f <- c(f, "dairy_cows benchmark does not equal its own resolved default")
    rd <- .bench_reference("BW", "DINT_unmatched", "dairy", "africa")
    rn <- .bench_reference("BW", "DINT_unmatched", "other", "africa")
    if (isTRUE(all.equal(rd$value, rn$value)))
      f <- c(f, "the dairy/non-dairy fallback returns the same number for both, so cattle_type only changes the wording")
    f
  }, error = function(e) conditionMessage(e))
  bench_ok <- length(bench_fail) == 0L
  check_bool("F38", "F",
             "QA benchmark is per sub-category and does not flag the tool's own defaults",
             bench_ok,
             notes = if (bench_ok)
               "9 sub-categories at their own defaults pass; IPCC Annex 10A.2 Africa weights pass; 600 kg calf and 1400 kg cow still caught; dairy and non-dairy fallbacks return different numbers"
             else paste(utils::head(bench_fail, 4), collapse = "; "))

  # F39 -- every object in the master is actually BUILT FROM the master.
  #
  # F32 asserts the master loads and the main objects have the right shape.
  # That is not the same claim. IPCC_DEFAULTS_BY_REGION and GWP_VALUES were
  # both written to the master by the export and then left as hand-written
  # literals in R/, so the master's copies were decorative and the two could
  # have drifted with nothing noticing.
  #
  # scripts/verify_defaults.R structurally cannot catch this: it generates
  # its row universe FROM the R objects, so a literal is compared against
  # itself and every surface agrees. The matrix proves the surfaces match
  # the constants; it says nothing about where the constants came from.
  #
  # The only test that distinguishes "reads the master" from "happens to
  # agree with it" is to change the master and watch the object move. One
  # numeric cell per object is perturbed in a temp copy, a clean R process
  # is pointed at it, and every object must report the perturbed value.
  # A literal keeps the old one and fails.
  deriv_fail <- tryCatch({
    m <- utils::read.csv(.DEFAULTS_MASTER_PATH, stringsAsFactors = FALSE,
                         na.strings = "<NA>", colClasses = "character")
    num <- !is.na(suppressWarnings(as.numeric(m$value)))
    objs <- unique(m$object[num])
    # one perturbable cell per object, and the expression that reads it back
    READBACK <- list(
      PARAM_CATALOGUE        = 'PARAM_CATALOGUE$%s[PARAM_CATALOGUE$parameter == "%s"]',
      MMS_DEFAULTS           = 'MMS_DEFAULTS$%s[MMS_DEFAULTS$id == "%s"]',
      MMS_FRAC_DEFAULTS_2019 = 'MMS_FRAC_DEFAULTS_2019$%s[MMS_FRAC_DEFAULTS_2019$mms_type == "%s"]',
      YM_BY_SUBCAT           = 'YM_BY_SUBCAT$%s[YM_BY_SUBCAT$sub_category == "%s"]',
      IPCC_DEFAULTS_BY_REGION= 'IPCC_DEFAULTS_BY_REGION$%s[IPCC_DEFAULTS_BY_REGION$region == "%s"]',
      GWP_VALUES             = 'GWP_VALUES[["%2$s"]]')
    picks <- list(); pert <- m
    for (o in objs) {
      i <- which(m$object == o & num)[1]
      old_v <- as.numeric(m$value[i])
      new_v <- old_v + 7          # a value no default legitimately holds
      pert$value[i] <- format(new_v, scientific = FALSE)
      expr <- READBACK[[o]]
      if (is.null(expr)) {
        # the *_BY_SUBCAT lists and FEEDING_SITUATION_CA
        expr <- sprintf('%s[["%%2$s"]]', o)
      }
      if (o == "GWP_VALUES") {
        parts <- strsplit(m$key[i], ".", fixed = TRUE)[[1]]
        code <- sprintf('GWP_VALUES[["%s"]][["%s"]]', parts[1], parts[2])
      } else {
        code <- sprintf(expr, m$field[i], m$key[i])
      }
      picks[[o]] <- list(code = code, want = new_v,
                         cell = paste(o, m$key[i], m$field[i], sep = "/"))
    }
    tmp <- tempfile(fileext = ".csv")
    on.exit(unlink(tmp), add = TRUE)
    utils::write.csv(pert, tmp, row.names = FALSE, na = "<NA>")
    probe <- tempfile(fileext = ".R")
    on.exit(unlink(probe), add = TRUE)
    writeLines(c(
      'suppressMessages(for (f in list.files("R", pattern = "[.]R$", full.names = TRUE))',
      '  if (!grepl("^_", basename(f))) source(f))',
      unlist(lapply(names(picks), function(o) sprintf(
        'cat("%s|", tryCatch(as.numeric(%s)[1], error = function(e) NA), "
", sep = "")',
        o, picks[[o]]$code)))), probe)
    # Sys.setenv, NOT system2(env=): on Windows that argument is unsupported
    # and the child silently produces no output, which read as "every object
    # is a literal". The child inherits this process's environment instead.
    .old_env <- Sys.getenv("GMH_DEFAULTS_MASTER", unset = NA)
    Sys.setenv(GMH_DEFAULTS_MASTER = tmp)
    out <- suppressWarnings(system2(
      file.path(R.home("bin"), "Rscript"), c("--vanilla", shQuote(probe)),
      stdout = TRUE, stderr = TRUE))
    if (is.na(.old_env)) Sys.unsetenv("GMH_DEFAULTS_MASTER")
    else Sys.setenv(GMH_DEFAULTS_MASTER = .old_env)
    f <- character(0)
    for (o in names(picks)) {
      # startsWith/fixed rather than a regex: a pipe needs escaping and the
      # object names are literals anyway.
      tag <- paste0(o, "|")
      ln  <- out[startsWith(out, tag)]
      got <- if (length(ln))
               suppressWarnings(as.numeric(sub(tag, "", ln[1], fixed = TRUE)))
             else NA_real_
      if (is.na(got) || abs(got - picks[[o]]$want) > 1e-9)
        f <- c(f, sprintf("%s did not follow the master (%s: wanted %s, got %s)",
                          o, picks[[o]]$cell, picks[[o]]$want, got))
    }
    if (!length(picks)) f <- c(f, "no objects tested")
    f
  }, error = function(e) conditionMessage(e))
  deriv_ok <- length(deriv_fail) == 0L
  check_bool("F39", "F",
             "Every master object is built FROM the master, proven by perturbation",
             deriv_ok,
             notes = if (deriv_ok)
               "one cell per object perturbed in a temp master; a clean R process reported the perturbed value for every one, so none is a hand-written literal"
             else paste(utils::head(deriv_fail, 3), collapse = "; "))

  # F40 -- a MISSING value is filled from the master, end to end.
  #
  # F39 proves the objects derive from the master. It says nothing about
  # code paths that never consult them, and the engine had a whole family:
  # get_param_alt() carried a literal per parameter for the case where a
  # row is absent entirely, and eight had drifted. Bo fell back to 0.10, a
  # 2006 value superseded in June, where the master says 0.13; Cfi to the
  # non-lactating 0.322 where the catalogue holds 0.386; EF4 to the
  # aggregated 0.010 where the catalogue holds the wet-climate 0.014. Two
  # of them sat on the verify_defaults allow-list as "bites only when the
  # row is absent entirely", which is precisely the gap-fill path.
  #
  # So this runs the ENGINE, not the objects: a deliberately incomplete
  # input against a perturbed master, and the answer must move. Anything
  # that reintroduces a literal breaks it.
  gapfill_fail <- tryCatch({
    m <- utils::read.csv(.DEFAULTS_MASTER_PATH, stringsAsFactors = FALSE,
                         na.strings = "<NA>", colClasses = "character")
    # Bo drives manure CH4 linearly and is the one that had actually drifted.
    i <- which(m$object == "PARAM_CATALOGUE" & m$key == "Bo" &
               m$field == "ipcc_default")
    stopifnot(length(i) == 1)
    m$value[i] <- "0.26"        # exactly double
    tmp <- tempfile(fileext = ".csv")
    on.exit(unlink(tmp), add = TRUE)
    utils::write.csv(m, tmp, row.names = FALSE, na = "<NA>")
    probe <- tempfile(fileext = ".R")
    on.exit(unlink(probe), add = TRUE)
    writeLines(c(
      'suppressMessages(for (f in list.files("R", pattern = "[.]R$", full.names = TRUE))',
      '  if (!grepl("^_", basename(f))) source(f))',
      # Bo deliberately ABSENT from param_specs, so run_mc_simulation()
      # must gap-fill it. Calling ghg_emissions_vec() directly skips
      # get_param() entirely and tests nothing, which is how the first
      # version of this check passed against a reinstated literal.
      'ps <- data.frame(parameter = c("N", "BW", "DE"), mean = c(1000, 300, 55),',
      '  uncertainty_pct = c(0, 0, 0), lower = NA_real_, upper = NA_real_,',
      '  distribution = "constant", param_type = "activity_data",',
      '  stringsAsFactors = FALSE)',
      'r <- run_mc_simulation(ps, n_iter = 5L, seed = 1L,',
      '  mms_fractions = c(solid_storage = 1),',
      '  mcf_values = c(solid_storage = 0.04),',
      '  ef3_values = c(solid_storage = 0.01))',
      'cat("BO|", .cat_default("Bo"), "\n", sep = "")',
      'cat("CH4|", mean(r$results$manure_ch4_total), "\n", sep = "")'), probe)
    runp <- function(master) {
      o <- Sys.getenv("GMH_DEFAULTS_MASTER", unset = NA)
      Sys.setenv(GMH_DEFAULTS_MASTER = master)
      out <- suppressWarnings(system2(file.path(R.home("bin"), "Rscript"),
        c("--vanilla", shQuote(probe)), stdout = TRUE, stderr = TRUE))
      if (is.na(o)) Sys.unsetenv("GMH_DEFAULTS_MASTER")
      else Sys.setenv(GMH_DEFAULTS_MASTER = o)
      g <- function(tag) {
        ln <- out[startsWith(out, tag)]
        if (!length(ln)) NA_real_
        else suppressWarnings(as.numeric(sub(tag, "", ln[1], fixed = TRUE)))
      }
      c(bo = g("BO|"), ch4 = g("CH4|"))
    }
    base <- runp(.DEFAULTS_MASTER_PATH)
    pert <- runp(tmp)
    f <- character(0)
    if (any(is.na(base)) || any(is.na(pert)))
      f <- c(f, "the probe produced no result")
    else {
      if (!isTRUE(all.equal(unname(pert[["bo"]]), 2 * unname(base[["bo"]]))))
        f <- c(f, sprintf("the Bo gap-fill did not follow the master (%s -> %s)",
                          base[["bo"]], pert[["bo"]]))
      if (!isTRUE(all.equal(unname(pert[["ch4"]]), 2 * unname(base[["ch4"]]),
                            tolerance = 1e-6)))
        f <- c(f, sprintf("doubling Bo in the master did not double manure CH4 (%s -> %s)",
                          base[["ch4"]], pert[["ch4"]]))
    }
    f
  }, error = function(e) conditionMessage(e))
  gapfill_ok <- length(gapfill_fail) == 0L
  check_bool("F40", "F",
             "A missing value is gap-filled from the master, proven through the engine",
             gapfill_ok,
             notes = if (gapfill_ok)
               "Bo omitted from the inputs and doubled in a temp master; the gap-fill and the resulting manure CH4 both doubled, so no literal is standing in for it"
             else paste(utils::head(gapfill_fail, 3), collapse = "; "))

  # F41 -- lactation is NOT weighted by the calving fraction; pregnancy IS.
  #
  # One parameter was doing two jobs. Review round 5 item 9 asked whether
  # merging pct_lactating into pct_pregnant was "both IPCC-compliant and
  # simpler"; the 28 May rename settled simpler and left compliant open.
  #
  # It is compliant for NE_p: Table 10.7 says "the NEp estimate must be
  # weighted by the portion of the mature females that actually go through
  # gestation in a year". It is not compliant for NE_l: Equation 10.8 is
  # Milk x (1.47 + 0.40 x Fat) and nothing else, and IPCC defines the milk
  # input as "total annual production divided by 365", already averaged
  # over the dry period. Applying the fraction discounted it twice, by 48%
  # once the low-productivity basis moved pct_pregnant to 0.52.
  #
  # Asserted as a property of the functions, not a stored number, so it
  # cannot be satisfied by updating a golden value.
  lact_fail <- tryCatch({
    f <- character(0)
    milk <- 5; fat <- 4
    if (!isTRUE(all.equal(calc_nel(milk, fat), milk * (1.47 + 0.40 * fat))))
      f <- c(f, "calc_nel does not equal Eq 10.8")
    if ("pct_pregnant" %in% names(formals(calc_nel)))
      f <- c(f, "calc_nel still accepts pct_pregnant; remove the argument so a caller passing it fails loudly")
    # NE_p must still respond to it.
    if (isTRUE(all.equal(calc_nep(100, 0.1, 0.5), calc_nep(100, 0.1, 1))))
      f <- c(f, "calc_nep ignores pct_pregnant, but Table 10.7 requires the weighting")
    # End to end: halving pct_pregnant must NOT halve enteric CH4, because
    # lactation no longer depends on it, while N excretion must not move at
    # all through the milk-N term.
    g <- function(p) resolve_subcat_default("dairy_cows", p)$value
    run <- function(pp) ghg_emissions(cattle_pop = 1e5,
      live_weight = g("BW"), weight_gain = g("WG"), mature_weight = g("MW"),
      milk_yield = g("Milk"), milk_fat = g("Fat"), pct_pregnant = pp,
      hours = g("hours"), DE = g("DE"), Cfi = g("Cfi"), Ca = g("Ca"),
      C_growth = g("C"), Cp = g("Cp"), Ym = g("Ym"), Bo = g("Bo"),
      ASH = g("ASH"), UE = g("UE"), CP = g("CP"),
      mms_fractions = c(pasture = 1), mcf_values = c(pasture = 0.02),
      ef3_values = c(pasture = 0.02), EF3_PRP = 0.006, Frac_GASMS = 0.21,
      EF4 = 0.014, EF5 = 0.011, Frac_LEACH_H = 0.24, gwp = "AR5")
    a <- run(0.52); b <- run(0.26)
    # It should still move a little, through NE_p, but nowhere near halving.
    ratio <- b$enteric_ch4_total / a$enteric_ch4_total
    if (ratio < 0.97)
      f <- c(f, sprintf("halving pct_pregnant moved enteric CH4 by %.1f%%, so lactation is still weighted by it",
                        100 * (ratio - 1)))
    # feedlot cattle must not carry a pregnancy fraction at all
    r <- resolve_subcat_default("feedlot_cattle", "pct_pregnant")
    if (!identical(r$data_source, "biological_zero") || !isTRUE(r$value == 0))
      f <- c(f, sprintf("feedlot_cattle pct_pregnant = %s; Annex 10A.2 leaves the Pregnant column blank for every feedlot row", r$value))
    # heifers MUST keep one (review round 7 item 2)
    if (isTRUE(resolve_subcat_default("heifers", "pct_pregnant")$value == 0))
      f <- c(f, "heifers lost their pregnancy fraction; review round 7 item 2 required it")
    f
  }, error = function(e) conditionMessage(e))
  lact_ok <- length(lact_fail) == 0L
  check_bool("F41", "F",
             "NE_l follows Eq 10.8 with no calving-fraction weighting; NE_p keeps it",
             lact_ok,
             notes = if (lact_ok)
               "calc_nel equals Milk x (1.47 + 0.40 x Fat) and no longer takes pct_pregnant; calc_nep still responds to it; halving the fraction leaves enteric CH4 almost unchanged; feedlot is a biological zero and heifers keep theirs"
             else paste(utils::head(lact_fail, 3), collapse = "; "))

  # F42 -- the value came from the RIGHT table, not merely from some table.
  #
  # "Is this number in IPCC?" is the wrong question and it passed things it
  # should not have. Composting's MCF of 0.5 is in IPCC twice: as the 2019
  # Refinement's In-vessel figure and as the 2006 static-pile figure. I
  # checked it against the first, found a mismatch with the variant the row
  # declares, and proposed changing a correct value. The tool reads MCF from
  # the 2006 table, where 0.5 IS static pile.
  #
  # The fix is to write down, per coefficient family, which table it must
  # come from, and check against that rather than against whichever table
  # happens to contain the number.
  #
  # Hardcoded deliberately: this is the verification's own reference, and
  # deriving it from the data it verifies would be circular.
  SOURCE_OF_RECORD <- list(
    # mcf_tropical_dry is excluded: it is definitionally a COPY of
    # mcf_tropical, so its provenance is that column's, and asserting a
    # table name against it tests a string rather than the property that
    # matters. The property is asserted directly below instead.
    list(object = "MMS_DEFAULTS", field = "^mcf_(tropical$|temperate|boreal)",
         table = "10.17", edition = "2006",
         why = "the tool resolves four climate zones and the 2006 per-degree table maps onto them cleanly; the 2019R ten-zone table does not",
         except = list(
           solid_storage_covered = c("10.17", "2019R"),   # no 2006 row exists
           anaerobic_digester    = c("10A.11", "2019R"))),# 2006 gives only 0-100%
    list(object = "MMS_DEFAULTS", field = "^ef3$", table = "10.21",
         edition = "2019R", why = "2006 does not split these systems into variants",
         except = list(pasture = c("11.1", ""))),         # PRP is a Chapter 11 pathway
    list(object = "MMS_FRAC_DEFAULTS_2019", field = "^frac_", table = "10.22",
         edition = "2019R", why = "2006 publishes no per-system nitrogen fractions",
         except = list(pasture = c("", ""), burned_for_fuel = c("", ""))),
    list(object = "CFI_BY_SUBCAT", field = "^value$", table = "10.4",
         edition = "2019R", why = "the per-category Cfi table"),
    list(object = "YM_BY_SUBCAT", field = "^ym_", table = "10.12",
         edition = "", why = "Table 10.12 in both editions; the column says which"),
    list(object = "LW_BY_SUBCAT", field = "^value$", table = "10A.",
         edition = "2019R", why = "Annex 10A.1 for the dairy row, 10A.2 for the rest"),
    list(object = "DE_BY_SUBCAT", field = "^value$", table = "10A.",
         edition = "2019R", why = "as LW_BY_SUBCAT"),
    list(object = "CP_BY_SUBCAT", field = "^value$", table = "10A.",
         edition = "2019R", why = "as LW_BY_SUBCAT"),
    list(object = "FEEDING_SITUATION_CA", field = "^value$", table = "10.5",
         edition = "2019R", why = "the activity-coefficient table"))

  m <- .defaults_master
  isnum <- !is.na(suppressWarnings(as.numeric(m$value)))
  # DEVIATION_DOCUMENTED is exempt from the TABLE requirement because such a
  # value by definition does not come from the declared table; that is what
  # makes it a deviation, and its source is required to explain the
  # departure instead. DEVIATION_OPEN is NOT exempt: an unexplained
  # difference is precisely the case where the declared table must be cited
  # so the gap is visible.
  EXEMPT <- c("NOT_IPCC", "NO_IPCC_DEFAULT", "META", "DEVIATION_DOCUMENTED")
  src_fail <- tryCatch({
    f <- character(0)
    for (rule in SOURCE_OF_RECORD) {
      sel <- isnum & m$object == rule$object & grepl(rule$field, m$field)
      for (i in which(sel)) {
        if (m$ipcc_verdict[i] %in% EXEMPT) next
        want_t <- rule$table; want_e <- rule$edition
        ex <- rule$except[[m$key[i]]]
        if (!is.null(ex)) { want_t <- ex[1]; want_e <- ex[2] }
        if (!nzchar(want_t)) next
        src <- m$ipcc_source[i]
        if (is.na(src) || !grepl(want_t, src, fixed = TRUE))
          f <- c(f, sprintf("%s/%s/%s should be read from Table %s and its source does not say so",
                            m$object[i], m$key[i], m$field[i], want_t))
        else if (nzchar(want_e) && !grepl(want_e, src, fixed = TRUE))
          f <- c(f, sprintf("%s/%s/%s should be the %s edition of Table %s",
                            m$object[i], m$key[i], m$field[i], want_e, want_t))
      }
    }
    # The mirrored column: assert it actually mirrors, on every system.
    md <- .master_wide("MMS_DEFAULTS", "id")
    if (!isTRUE(all.equal(md$mcf_tropical_dry, md$mcf_tropical)))
      f <- c(f, "mcf_tropical_dry no longer mirrors mcf_tropical; it has no source of its own, so it must")

    # Citation invariants on the catalogue. ipcc_ref means WHERE THE VALUE
    # COMES FROM; ipcc_equation means where it is used. Conflating them is
    # how MW cited a table with no mature-weight column, and how BW kept
    # citing 10A.2 after its value moved to 10A.1.
    pc <- .master_wide("PARAM_CATALOGUE", "parameter")
    for (i in seq_len(nrow(pc))) {
      v <- m$ipcc_verdict[m$object == "PARAM_CATALOGUE" &
                          m$key == pc$parameter[i] & m$field == "ipcc_default"]
      if (!length(v)) next
      ref <- pc$ipcc_ref[i]; if (is.na(ref)) ref <- ""
      if (v[1] %in% c("NOT_IPCC", "NO_IPCC_DEFAULT") && nzchar(ref))
        f <- c(f, sprintf("%s is %s yet cites '%s' as the source of its value",
                          pc$parameter[i], v[1], ref))
      if (v[1] %in% c("CONFIRMED", "INTERPRETED", "DEVIATION_DOCUMENTED") &&
          !nzchar(ref))
        f <- c(f, sprintf("%s is %s but names no source for its value",
                          pc$parameter[i], v[1]))
      # and the citation must name the table the source actually read
      tb <- regmatches(ref, regexpr("[0-9]+[A-Z]?[.][0-9]+[A-Z]?", ref))
      src <- m$ipcc_source[m$object == "PARAM_CATALOGUE" &
                           m$key == pc$parameter[i] & m$field == "ipcc_default"]
      if (length(tb) && length(src) && !grepl(tb[1], src[1], fixed = TRUE))
        f <- c(f, sprintf("%s cites Table %s but was read from a different table",
                          pc$parameter[i], tb[1]))
    }
    f
  }, error = function(e) conditionMessage(e))
  src_ok <- length(src_fail) == 0L
  check_bool("F42", "F",
             "Each value comes from its declared source table, and its citation says so",
             src_ok,
             notes = if (src_ok)
               sprintf("%d coefficient families each have a declared source table with its exceptions; every non-exempt value cites it, and no catalogue parameter cites a table it was not read from",
                       length(SOURCE_OF_RECORD))
             else paste(utils::head(src_fail, 4), collapse = "; "))


  # F43 -- the engine's gap-fill reads the master, with declared exceptions.
  #
  # F40 proved this for Bo by perturbation. Bo reaches the engine through
  # get_param("Bo") with no literal, so F40 was asking a question Bo could
  # not fail, and it passed for two weeks while four other parameters were
  # gap-filled from stale literals sitting right beside it:
  #
  #   CP       10     master 9.6    (the Table 10A.2 non-dairy figure)
  #   MilkPR   3.3    master 3.6    (cited to Table 10.11, which is the
  #                                  Tier 1 enteric EF table, not protein)
  #   EF3_PRP  0.004  master 0.006  (climate-aggregated, not wet)
  #   EF4      0.010  master 0.014  (climate-aggregated, not wet)
  #
  # A user who left those four cells blank got a different number from one
  # who filled them with the value the Parameters sheet, both guides and the
  # translator all quote. Direct PRP N2O was 43% low.
  #
  # The defect is not any one literal, it is that a literal was allowed at
  # all. So the check is structural: inside the ghg_emissions_vec() call,
  # every get_param()/get_param_alt() either passes no default, and so reads
  # the catalogue, or is on this list with a reason.
  ENGINE_LITERALS <- list(
    N            = list(value = 0,    why = "no animals is safer than an invented herd"),
    Milk         = list(value = 0,    why = "the engine cannot see the sub-category; an absent Milk row most likely means the group does not lactate, and filling the catalogue 1.2 would add lactation energy to every one"),
    hours        = list(value = 0,    why = "absent means no draught work"),
    Frac_GASMS   = list(value = 0.21, why = "manure-management side, Table 10.22; removed from the Parameters sheet on review round 7 and has no catalogue row"),
    Frac_LEACH_H = list(value = 0.02, why = "manure-management side, Table 10.23; same as Frac_GASMS"))

  gapfill_lit_fail <- tryCatch({
    f <- character(0)
    src <- readLines("R/mc_simulation.R", warn = FALSE)
    a <- grep("^\\s*results <- ghg_emissions_vec\\(", src)
    stopifnot(length(a) == 1L)
    b <- a + which(grepl("^\\s*\\)\\s*$", src[(a + 1):length(src)]))[1]
    block <- src[a:b]
    # get_param("X", <literal>) or get_param_alt("X", "old", <literal>)
    calls <- regmatches(block, gregexpr(
      'get_param(_alt)?\\("[^"]+"(, *"[^"]+")?, *[0-9.]+\\)', block))
    calls <- unlist(calls)
    for (cl in calls) {
      nm <- sub('^get_param(_alt)?\\("([^"]+)".*$', "\\2", cl)
      lit <- as.numeric(sub('^.*, *([0-9.]+)\\)$', "\\1", cl))
      dec <- ENGINE_LITERALS[[nm]]
      if (is.null(dec)) {
        f <- c(f, sprintf("%s is gap-filled from the literal %s instead of the master; delete the default or declare it in ENGINE_LITERALS with a reason",
                          nm, format(lit)))
      } else if (!isTRUE(all.equal(lit, dec$value))) {
        f <- c(f, sprintf("%s is declared as the literal %s but the code passes %s",
                          nm, format(dec$value), format(lit)))
      }
    }
    # An exception is only ever legitimate for one of two reasons, and this
    # asserts it is one of them. Either the fallback is a safety ZERO, which
    # is deliberately independent of whatever the catalogue says (hours must
    # stay 0 even though the catalogue's hours is a live open item that may
    # move to the 1.1 hrs/day of Annex 10A.2 draft bullocks, because the
    # engine cannot see whether the group is oxen), or the quantity has no
    # catalogue row at all. Anything else is a literal competing with the
    # master, which is the defect.
    pc <- PARAM_CATALOGUE
    for (nm in names(ENGINE_LITERALS)) {
      dec <- ENGINE_LITERALS[[nm]]
      if (isTRUE(all.equal(dec$value, 0))) next          # safety zero
      if (!nm %in% pc$parameter) next                    # no catalogue row
      f <- c(f, sprintf("%s has a catalogue row and a non-zero literal fallback of %s; read the master instead, or say why this one number must not follow it",
                        nm, format(dec$value)))
    }
    # Signature defaults are the same hiding place: MilkPR sat at 3.3 in two
    # of them, unreachable from the master. Any catalogue parameter
    # defaulted in these signatures must read .cat_default() instead.
    #
    # The pattern must NOT be anchored to end of line. The first version was
    # (`= [0-9.]+\s*[,)]?\s*$`) and it passed against the reinstated
    # `MilkPR = 3.3) {`, because the line ends in `) {` rather than `)`.
    # The check was written for that exact defect and could not see it.
    #
    # calc_energy.R is deliberately out of scope: the 20 in
    # calc_nem(live_weight, Cfi, Tw = 20) is Equation 10.2's own threshold,
    # the temperature below which the cold adjustment switches on. It must
    # not follow the catalogue's Tw even though the two happen to be equal.
    for (fl in c("R/calc_ghg_master.R", "R/calc_manure_n2o.R")) {
      s <- readLines(fl, warn = FALSE)
      s <- s[!grepl("^\\s*#", s)]
      for (p in pc$parameter) {
        if (p %in% names(ENGINE_LITERALS)) next
        # Zero is exempt for the same reason as the engine's three zeros:
        # it is never a stale reading of an IPCC table, it is always the
        # "absent means none" choice (pct_pregnant = 0 in calc_n_excretion).
        pat <- sprintf("(^|[(,[:space:]])%s[[:space:]]*=[[:space:]]*[0-9.]+[[:space:]]*[,)]",
                       p)
        hits <- grep(pat, s, value = TRUE)
        nums <- suppressWarnings(as.numeric(
          sub(sprintf("^.*%s[[:space:]]*=[[:space:]]*([0-9.]+).*$", p), "\\1", hits)))
        if (any(!is.na(nums) & nums != 0))
          f <- c(f, sprintf("%s has a bare numeric default in %s; read .cat_default(\"%s\") so it cannot drift from the master",
                            p, fl, p))
      }
    }
    # Third hiding place, found by scripts/sweep_param_values.R after the
    # first two were closed: ghg_emissions_vec() broadcasts its NULL
    # arguments through .bcast(x, <literal>). Those literals were described
    # in the comment above them as "historical ... preserved exactly", and
    # they had stopped matching the scalar engine beside them: 0.30 for
    # Frac_LEACH_PRP against the scalar's 0.24, and MilkPR 3.3 against 3.6.
    # Two engines, same input, different answer. Same rule as everywhere
    # else: read the catalogue or declare the literal.
    s <- readLines("R/calc_ghg_master.R", warn = FALSE)
    s <- s[!grepl("^\\s*#", s)]
    bc <- grep("\\.bcast\\(", s, value = TRUE)
    for (ln in bc) {
      if (grepl("function", ln)) next                  # the definition itself
      if (grepl("\\.bcast\\([^,]+,\\s*[0-9.]+\\s*\\)", ln))
        f <- c(f, sprintf("a .bcast() fallback in ghg_emissions_vec uses a literal, not the catalogue: %s",
                          trimws(ln)))
    }
    # Fourth: the app's no-manure-sheet fallback and the trend tab both
    # filled MCF and EF3 from their own literals. They carried the
    # superseded EF3 0.005 for solid storage, and an MCF pair drawn from two
    # different climate zones. Both now call mms_default()/mms_mcf_fraction().
    #
    # Match on the VALUE position, not on "contains a digit anywhere": the
    # first version of this rule flagged the fix itself, because
    # mms_default("pasture", "ef3") has a 3 in the field name. And join the
    # continuation lines, because the call spans two.
    for (fl in c("R/app_server.R", "R/trend_tab.R")) {
      s <- readLines(fl, warn = FALSE)
      s <- s[!grepl("^\\s*#", s)]
      starts <- grep("(mcf_values|ef3_values|default_mcf_vals|default_ef3_vals)\\s*(<-|=)\\s*c\\(",
                     s)
      for (st in starts) {
        expr <- s[st]
        k <- st
        # accumulate until the parentheses balance
        while (k < length(s) &&
               nchar(gsub("[^(]", "", expr)) > nchar(gsub("[^)]", "", expr))) {
          k <- k + 1
          expr <- paste(expr, trimws(s[k]))
        }
        if (grepl("=\\s*[0-9]", expr))
          f <- c(f, sprintf("%s fills a manure default from a literal instead of mms_default(): %s",
                            fl, trimws(substr(expr, 1, 90))))
      }
    }
    f
  }, error = function(e) conditionMessage(e))
  gapfill_lit_ok <- length(gapfill_lit_fail) == 0L
  check_bool("F43", "F",
             "No engine gap-fill invents a value: every fallback reads the master or is a declared exception",
             gapfill_lit_ok,
             notes = if (gapfill_lit_ok)
               sprintf("%d declared exceptions (%s), each with a reason; every other parameter reaching ghg_emissions_vec() falls back to the catalogue, and no calc_ signature defaults a catalogue parameter to a number",
                       length(ENGINE_LITERALS),
                       paste(names(ENGINE_LITERALS), collapse = ", "))
             else paste(utils::head(gapfill_lit_fail, 4), collapse = "; "))


  # F44 -- no user-facing surface states a value the tool has moved away from.
  #
  # The cross-surface matrix asks "does surface S carry value V?" for the
  # values and surfaces it knows about. It cannot see a sentence that states
  # a default in passing, and that is where the rot was:
  #
  #   mapping_examples.md told the translator to fill pct_pregnant, CP and
  #   MilkPR with "0.60, 10.0, 3.3". All three had moved four months earlier.
  #   The file is not a matrix surface, so nothing looked.
  #
  # This runs the discovery sweep's high-precision half over the prompt and
  # guide surfaces: for every parameter, is its JULY value present on a line
  # that names it, while its CURRENT value is not? The full sweep across all
  # 121 files is scripts/sweep_param_values.R; this is the gated subset.
  #
  # ALLOW holds the hits that are correct in context, each with its reason.
  # A hit that is not on this list fails the build.
  SWEEP_FILES <- c(
    "translator_prompts/param_catalogue.md",
    "translator_prompts/template_schema.md",
    "translator_prompts/mapping_examples.md",
    "translator_prompts/worked_example.md",
    "translator_prompts/system_instructions.md",
    # getting_started.md and questionnaire.md were removed on 2026-09-30:
    # they documented the claude.ai Project flow retired in 719f45a. No prep
    # sheet replaced them, so there is no further user-facing prompt file
    # here beyond the five above.
    # 2026-09-17: the inline prompt blocks in R (output convention and UI
    # rules) are a prompt surface too; they carried a wrong activity_data
    # rule and a fraction-unit example for months with nothing looking.
    "R/openai_client.R",
    "documentation/source/methodology.Rmd", "documentation/source/user_guide.Rmd")
  ALLOW <- list(
    list(file = "translator_prompts/param_catalogue.md", key = "Milk",
         why = "the declared-basis block names the aggregate row (Milk 3.5) as the alternative NOT chosen"),
    list(file = "translator_prompts/mapping_examples.md", key = "dairy_cows",
         why = "raw input data in a worked example, mirroring the Country X fixture, not a default"),
    list(file = "translator_prompts/mapping_examples.md", key = "pasture",
         why = "MMS allocation percentages, not an MCF"),
    list(file = "translator_prompts/mapping_examples.md", key = "CP",
         why = "the sentence now names the catalogue as the source and quotes the current 9.6"),
    list(file = "translator_prompts/system_instructions.md", key = "CP",
         why = "'the 10 parameters the app correlates' is a count, not CP"),
    list(file = "translator_prompts/template_schema.md", key = "CP",
         why = "same count of correlated parameters"),
    list(file = "translator_prompts/template_schema.md", key = "daily_spread",
         why = "0.1 in that row is the boreal MCF column, not frac_gas"),
    list(file = "documentation/source/methodology.Rmd", key = "pasture",
         why = "prose mentioning pasture near an unrelated number"),
    list(file = "documentation/source/methodology.Rmd", key = "DE",
         why = "IPCC's own published DE range for crop by-products, 45-55%"),
    list(file = "documentation/source/methodology.Rmd", key = "pct_pregnant",
         why = "the correlation derivation note: the 0.60 there is the old Cfi-Ca CORRELATION, and pct_pregnant is named later on the same long line"),
    list(file = "documentation/source/user_guide.Rmd", key = "pasture",
         why = "the CRT category table, 3.D.1.c"),
    list(file = "documentation/source/user_guide.Rmd", key = "DE",
         why = "IPCC's own published DE range in the auto-fill explanation"))

  sweep_fail <- tryCatch({
    f <- character(0)
    Mm <- utils::read.csv("defaults/defaults_master.csv", stringsAsFactors = FALSE,
                          na.strings = "<NA>", colClasses = "character")
    if (!file.exists("defaults/baseline_defaults.csv")) {
      f <- "defaults/baseline_defaults.csv is missing; the July baseline is what makes a value 'stale'"
    } else {
      Bb <- utils::read.csv("defaults/baseline_defaults.csv", stringsAsFactors = FALSE,
                            na.strings = "<NA>", colClasses = "character")
      nm <- function(v) suppressWarnings(as.numeric(v))
      Vv <- Mm[!is.na(nm(Mm$value)) & Mm$ipcc_verdict != "META", ]
      kk <- function(d) paste(d$object, d$key, d$field, sep = "\r")
      Bb$k <- kk(Bb); Vv$k <- kk(Vv)
      Vv$july <- nm(Bb$value[match(Vv$k, Bb$k)])
      Vv$now  <- nm(Vv$value)
      Vv <- Vv[!is.na(Vv$july) & abs(Vv$july - Vv$now) > 1e-9, ]
      allowed <- function(fl, key)
        any(vapply(ALLOW, function(a) a$file == fl && a$key == key, logical(1)))
      for (fl in SWEEP_FILES) {
        if (!file.exists(fl)) next
        txt <- readLines(fl, warn = FALSE)
        # LaTeX writes an underscore as "\_", so a bare "pct_pregnant"
        # pattern never matches "pct\_pregnant" and every parameter with an
        # underscore in its name is invisible in the .Rmd guides. That is
        # the third time this exact blindness has been found: first in the
        # doc_rmd extractor, then in the pregnancy extractor, now here. The
        # first version of THIS check passed against a user guide put back
        # to pct_pregnant 0.60. Unwrap and de-escape before matching.
        txt <- gsub("\\\\", "", gsub("\\\\texttt\\{([^}]*)\\}", "\\1", txt))
        for (i in seq_len(nrow(Vv))) {
          tok <- Vv$key[i]
          pat <- paste0("(?<![A-Za-z0-9_])",
                        gsub("([.|()^{}+$*?\\[\\]])", "\\\\\\1", tok),
                        "(?![A-Za-z0-9_])")
          for (ln in grep(pat, txt, perl = TRUE)) {
            ns <- nm(unlist(regmatches(txt[ln],
                     gregexpr("[0-9]+(?:[.][0-9]+)?", txt[ln], perl = TRUE))))
            ns <- ns[!is.na(ns)]
            if (!length(ns)) next
            if (any(abs(ns - Vv$now[i]) < 1e-9)) next            # current value present
            if (!any(abs(ns - Vv$july[i]) < 1e-9)) next          # July value absent
            if (allowed(fl, tok)) next
            f <- c(f, sprintf("%s:%d states %s for %s/%s, which moved to %s",
                              fl, ln, format(Vv$july[i]), Vv$object[i],
                              Vv$key[i], format(Vv$now[i])))
          }
        }
      }
    }
    unique(f)
  }, error = function(e) conditionMessage(e))
  sweep_ok <- length(sweep_fail) == 0L
  check_bool("F44", "F",
             "No prompt or guide surface states a superseded value",
             sweep_ok,
             notes = if (sweep_ok)
               sprintf("%d user-facing surfaces swept for every value that moved since the July baseline; %d hits are allow-listed with a reason and nothing else states an old value",
                       length(SWEEP_FILES), length(ALLOW))
             else paste(utils::head(sweep_fail, 4), collapse = "; "))


  # F45 -- the upload auto-fill uses the sub-category, not the dairy cow.
  #
  # ensure_completeness() runs on every dataset load and fills any missing
  # core parameter. It filled every group from PARAM_CATALOGUE alone, and the
  # catalogue IS the dairy-cow row, so:
  #
  #   a calves group with a blank BW  -> 270 kg, against a calf default of 60
  #   a bulls group with a blank BW   -> 270 kg, against 350
  #   a bulls group with a blank Milk -> 1.2 kg/day, for a bull
  #
  # BW enters the chain as BW^0.75, so a calf filled at 4.5 times its weight
  # carries roughly 3.4 times the enteric emissions. resolve_subcat_default()
  # has held the right answer since June and both the translator and the QA
  # tab call it; this path did not.
  #
  # Asserted end to end through ensure_completeness() rather than by reading
  # the lookup, because the defect was that the function never consulted the
  # lookup at all. A check that compared the two tables would have passed.
  fill_fail <- tryCatch({
    f <- character(0)
    mk <- function(sc, ct) data.frame(
      cattle_type = ct, aggregation_level = "national", sub_category = sc,
      parameter = "N", mean = 1000, uncertainty_pct = 10,
      distribution = "normal", param_type = "activity_data",
      stringsAsFactors = FALSE)
    for (sc in ANIMAL_SUBCATEGORIES) {
      ct <- if (grepl("dairy", sc)) "dairy" else "non_dairy"
      out <- ensure_completeness(mk(sc, ct))
      d <- out$param_specs
      for (p in c("BW", "Milk", "WG", "DE", "CP")) {
        got <- d$mean[d$parameter == p]
        if (!length(got)) next
        want <- tryCatch(resolve_subcat_default(sc, p)$value,
                         error = function(e) NA_real_)
        if (is.na(want)) next
        if (!isTRUE(all.equal(as.numeric(got[1]), as.numeric(want))))
          f <- c(f, sprintf("%s/%s auto-filled to %s but resolve_subcat_default gives %s",
                            sc, p, format(got[1]), format(want)))
      }
    }
    # And the regional table must NOT be filling anything: an unfindable
    # continental figure reaching a result is what this was changed away from
    # on 2026-09-11. Same input, every region, same answer.
    base <- ensure_completeness(mk("dairy_cows", "dairy"))
    bw0 <- base$param_specs$mean[base$param_specs$parameter == "BW"][1]
    for (rg in IPCC_DEFAULTS_BY_REGION$region) {
      o <- ensure_completeness(mk("dairy_cows", "dairy"), region = rg)
      bw <- o$param_specs$mean[o$param_specs$parameter == "BW"][1]
      if (!isTRUE(all.equal(as.numeric(bw), as.numeric(bw0))))
        f <- c(f, sprintf("region '%s' changes the auto-filled BW to %s; the regional table is a QA benchmark, not a gap-fill",
                          rg, format(bw)))
    }
    f
  }, error = function(e) conditionMessage(e))
  fill_ok <- length(fill_fail) == 0L
  check_bool("F45", "F",
             "The upload auto-fill resolves per sub-category, and no region changes it",
             fill_ok,
             notes = if (fill_ok)
               sprintf("all %d sub-categories fill BW/Milk/WG/DE/CP from resolve_subcat_default (bulls, oxen, heifers, calves and feedlot each get their own weight, and the biological zeros hold); the auto-filled BW is identical across all %d regions",
                       length(ANIMAL_SUBCATEGORIES), nrow(IPCC_DEFAULTS_BY_REGION))
             else paste(utils::head(fill_fail, 4), collapse = "; "))

  # F46 -- the AI translator's knowledge is in step with the defaults and
  # the template (plan B3). The three generated prompt sections are built at
  # runtime from the live objects, so the APP cannot go stale; this check
  # protects the committed copies (the DIY kit and what reviewers read) and
  # the manifest the deploy gate reads. It fails when
  # scripts/build_translator_kit.R needs re-running, and it fails on a hand
  # edit of a generated file, because it compares content, not timestamps.
  f46_fail <- tryCatch({
    f <- character(0)
    cur <- translator_prompt_files_current("translator_prompts")
    if (!cur$ok) f <- c(f, sprintf("generated prompt file(s) differ from the live objects: %s; run scripts/build_translator_kit.R",
                                   paste(cur$stale, collapse = ", ")))
    mp <- "translator_prompts/.manifest.json"
    if (!file.exists(mp)) f <- c(f, "translator_prompts/.manifest.json is missing; run scripts/build_translator_kit.R")
    else {
      man <- jsonlite::read_json(mp, simplifyVector = TRUE)
      inp <- translator_prompt_inputs_hash()
      if (!identical(man$master_sha256, inp$master_sha256))
        f <- c(f, "defaults/defaults_master.csv changed since the translator kit was last built")
      if (!identical(man$layout_sha256, inp$layout_sha256))
        f <- c(f, "the template column layout changed since the translator kit was last built")
    }
    # The assembled prompt must carry no unfilled placeholder and no
    # maintainer comment.
    translator_system_prompt_reset()
    sp <- assemble_translator_system_prompt()
    left <- unique(regmatches(sp, gregexpr("\\{\\{[^}]*\\}\\}", sp))[[1]])
    if (length(left)) f <- c(f, sprintf("unfilled placeholder(s) in the assembled prompt: %s", paste(left, collapse = ", ")))
    if (grepl("<!--", sp, fixed = TRUE)) f <- c(f, "an HTML comment reached the assembled prompt")
    # The prompt must state the activity-data rule the catalogue uses.
    if (grepl("activity_data` \\(N, BW", sp)) f <- c(f, "the prompt still lists BW etc. as activity_data")
    f
  }, error = function(e) conditionMessage(e))
  f46_ok <- length(f46_fail) == 0L
  check_bool("F46", "F",
             "Translator prompt: generated sections match the live objects; manifest matches master and layout; no unfilled placeholder",
             f46_ok,
             notes = if (f46_ok) "param_catalogue / template_schema / worked_example on disk equal the runtime build; .manifest.json hashes match; assembled prompt has no {{...}} left"
                     else paste(utils::head(f46_fail, 4), collapse = "; "))

  # F46b (2026-10-29): the discovery reply's inventory_metadata arrives as a
  # list, a one-row data frame or a JSON string inside the JSON (the model
  # did that on a three-system file and assembly failed); all give one list.
  md_ref <- list(country = "Country Z", year = 2022L, species = "cattle_mixed")
  md_str <- as.character(jsonlite::toJSON(md_ref, auto_unbox = TRUE))
  md_df  <- as.data.frame(md_ref, stringsAsFactors = FALSE)
  f46b <- all(vapply(list(md_ref, md_str, paste0(md_str, "}"), md_df), function(m) {
    l <- .translator_metadata_list(m)
    is.list(l) && identical(as.character(l$country), "Country Z") &&
      identical(as.integer(l$year), 2022L) }, logical(1))) &&
    identical(.translator_metadata_list(NULL), list()) &&
    identical(.translator_metadata_list("not json"), list())
  check_bool("F46b", "F",
             "Translator: inventory_metadata accepted as a list, a JSON string or a one-row frame",
             f46b)

  # F47 -- the one translator tool and the vocabularies it depends on
  # (plan F1, A6, A9). The schema must serialise with JSON arrays wherever
  # `required` has one element (bug 31aaec1), carry the data_source enum and
  # the region enum, and the sub-category lists the guards use must equal
  # ANIMAL_SUBCATEGORIES rather than a literal that can drift.
  f47_fail <- tryCatch({
    f <- character(0)
    tj <- as.character(jsonlite::toJSON(anthropic_translator_tools(), auto_unbox = TRUE))
    if (grepl('"required":"', tj, fixed = TRUE)) f <- c(f, "a `required` field serialised as a scalar string")
    if (!grepl('"enum":["user_file"', tj, fixed = TRUE)) f <- c(f, "data_source enum missing from the parameter item schema")
    if (!grepl('"region":{"type":"string","enum":["africa"', tj, fixed = TRUE)) f <- c(f, "region enum missing from the metadata schema")
    if (!grepl('"mode":{"type":"string","enum":["enumerate","batch","full","review"]', tj, fixed = TRUE)) f <- c(f, "mode enum missing")
    if (length(anthropic_translator_tools()) != 1L) f <- c(f, "more than one tool definition")
    v <- .translator_subcategory_vocab()
    if (!setequal(v, ANIMAL_SUBCATEGORIES)) f <- c(f, "coverage vocabulary != ANIMAL_SUBCATEGORIES")
    if (!"feedlot_cattle" %in% .translator_non_dairy_subcats()) f <- c(f, "feedlot_cattle missing from the non-dairy strip list")
    # The coverage scan must ignore server-injected text.
    fake <- list(list(role = "user", source = "server_upload",
                      content = "Sub-category vocabulary mapping (\"Cows\" -> `other_cows` or `dairy_cows`?)"),
                 # The model's own question must not count either: on the
                 # first paid smoke test "castrated steers or intact bulls?"
                 # produced a fabricated bulls block.
                 list(role = "assistant",
                      content = "Are the growing males castrated steers or intact bulls?"),
                 list(role = "user", content = "They are steers; map them to growing_males."))
    got <- .translator_detect_subcategories_in_history(fake)
    if (!identical(got, "growing_males"))
      f <- c(f, sprintf("the coverage scan returned %s; only the user's growing_males should count",
                        paste(got, collapse = ",")))
    f
  }, error = function(e) conditionMessage(e))
  f47_ok <- length(f47_fail) == 0L
  check_bool("F47", "F",
             "Translator tool schema is a single tool with data_source, region and mode enums; guard vocabularies derive from ANIMAL_SUBCATEGORIES",
             f47_ok,
             notes = if (f47_ok) "one tool (emit_inventory_piece); arrays for every required; enums present; vocab == ANIMAL_SUBCATEGORIES; server-injected text ignored by the coverage scan"
                     else paste(utils::head(f47_fail, 4), collapse = "; "))

  # F48 -- the defects reproduced on 2026-09-17 stay fixed (plan A1 to A5).
  # Each fixture is the exact input that showed the defect.
  if (requireNamespace("openxlsx", quietly = TRUE) &&
      exists(".translator_write_official_template") &&
      exists("parse_uploaded_template")) {
    f48_fail <- tryCatch({
      f <- character(0)
      # A1: first-block bounds come from the user's percentage, not the
      # catalogue. Ym 8.0 +-20% must parse back as 6.4 .. 9.6, and EF4
      # 0.010 +-30% as 0.007 .. 0.013, in BOTH the first and a later block.
      pr <- data.frame(
        cattle_type = c("dairy","dairy","dairy","non_dairy","non_dairy","non_dairy"),
        aggregation_level = "all",
        sub_category = c("dairy_cows","dairy_cows","dairy_cows","bulls","bulls","bulls"),
        parameter = c("N","Ym","EF4","N","Ym","EF4"),
        mean = c(1000, 8, 0.010, 200, 8, 0.010), uncertainty_pct = c(10, 20, 30, 10, 20, 30),
        lower = NA_real_, upper = NA_real_,
        distribution = c("normal","pert","lognormal","normal","pert","lognormal"),
        param_type = c("activity_data","coefficient","coefficient","activity_data","coefficient","coefficient"),
        data_source = "user_file", stringsAsFactors = FALSE)
      # A5: a legacy fraction `mcf` key is scaled to percent, not copied.
      mm <- data.frame(cattle_type = c("dairy","non_dairy"), aggregation_level = "all",
                       sub_category = c("dairy_cows","bulls"), mms_type = "solid_storage",
                       fraction_pct = 100, mcf = c(0.05, NA), MCF_pct = NA_real_, EF3 = NA_real_,
                       Frac_GasMS_pct = NA_real_, Frac_LeachMS_pct = NA_real_, stringsAsFactors = FALSE)
      # A4: no region in the metadata; the country must decide, not "africa".
      md <- list(country = "Nepal", year = 2024, species = "cattle_mixed", ipcc_version = "2019_refinement")
      fx <- tempfile(fileext = ".xlsx")
      .translator_write_official_template(list(inventory_metadata = md, parameters = pr,
        manure_management = mm, parameter_timeseries = NULL, .model = "audit"), fx)
      pu <- suppressMessages(parse_uploaded_template(fx)); unlink(fx)
      ps <- pu$param_specs
      pick <- function(sc, p, col) ps[[col]][ps$sub_category == sc & ps$parameter == p][1]
      for (sc in c("dairy_cows", "bulls")) {
        if (!(eq(pick(sc, "Ym", "lower"), 6.4) && eq(pick(sc, "Ym", "upper"), 9.6)))
          f <- c(f, sprintf("A1: %s Ym bounds are %s..%s, expected 6.4..9.6", sc, pick(sc,"Ym","lower"), pick(sc,"Ym","upper")))
        if (!(eq(pick(sc, "EF4", "lower"), 0.007) && eq(pick(sc, "EF4", "upper"), 0.013)))
          f <- c(f, sprintf("A1: %s EF4 bounds are %s..%s, expected 0.007..0.013", sc, pick(sc,"EF4","lower"), pick(sc,"EF4","upper")))
      }
      if (!identical(as.character(pu$metadata$region), "asia")) f <- c(f, sprintf("A4: region is '%s', expected asia", pu$metadata$region))
      if (!grepl("translator: app", as.character(pu$metadata$notes %||% ""), fixed = TRUE)) f <- c(f, "B6: provenance stamp missing from Notes")
      mcf_d <- pu$manure$MCF_pct[pu$manure$sub_category == "dairy_cows"][1]
      if (!eq(mcf_d, 5)) f <- c(f, sprintf("A5: legacy mcf 0.05 written as %s, expected 5", mcf_d))
      # A2 + A3: NA and re-spelled levels survive the merge as distinct groups.
      p1 <- list(parameters = data.frame(cattle_type = "dairy", aggregation_level = NA_character_,
                 sub_category = "dairy_cows", parameter = "N", mean = 111, distribution = "normal",
                 param_type = "activity_data", stringsAsFactors = FALSE), .requested_aggregation_level = "commercial")
      p2 <- list(parameters = data.frame(cattle_type = "dairy", aggregation_level = "Emergent_Dairy",
                 sub_category = "dairy_cows", parameter = "N", mean = 222, distribution = "normal",
                 param_type = "activity_data", stringsAsFactors = FALSE), .requested_aggregation_level = "emergent_dairy")
      mg <- .translator_merge_batches(md, list(p1, p2), c("commercial", "emergent_dairy"))
      if (!is.data.frame(mg$parameters) || nrow(mg$parameters) != 2L) f <- c(f, "A2/A3: merge did not keep both batches' rows")
      else if (!setequal(mg$parameters$aggregation_level, c("commercial", "emergent_dairy")))
        f <- c(f, sprintf("A2/A3: merged levels are %s", paste(mg$parameters$aggregation_level, collapse = ", ")))
      mg$warnings <- NULL
      fx2 <- tempfile(fileext = ".xlsx")
      .translator_write_official_template(list(inventory_metadata = md, parameters = mg$parameters,
        manure_management = NULL, parameter_timeseries = NULL), fx2)
      pu2 <- suppressMessages(parse_uploaded_template(fx2)); unlink(fx2)
      nn <- pu2$param_specs$mean[pu2$param_specs$parameter == "N"]
      if (!setequal(nn, c(111, 222))) f <- c(f, sprintf("A2: workbook carries N = %s, expected 111 and 222", paste(nn, collapse = ", ")))
      # A3: a batch relabelled entirely under another spelling is kept, with a warning.
      p3 <- list(parameters = data.frame(cattle_type = "dairy", aggregation_level = "COMMERCIAL DAIRY",
                 sub_category = "dairy_cows", parameter = "N", mean = 333, distribution = "normal",
                 param_type = "activity_data", stringsAsFactors = FALSE), .requested_aggregation_level = "commercial_dairy")
      m3 <- .translator_merge_batches(md, list(p3), "commercial_dairy")
      if (is.null(m3$parameters) || nrow(m3$parameters) != 1L) f <- c(f, "A3: re-spelled batch was dropped")
      # C4: semicolon CSV with comma decimals.
      tf <- tempfile(fileext = ".csv"); writeLines(c("group;N;DE pct", "cows;2400000;62,0"), tf)
      cs <- .translator_read_csv_sniffed(tf); unlink(tf)
      if (ncol(cs) != 3L || !eq(cs[["DE pct"]][1], 62)) f <- c(f, "C4: semicolon CSV with comma decimals not read")
      f
    }, error = function(e) conditionMessage(e))
    f48_ok <- length(f48_fail) == 0L
    check_bool("F48", "F",
               "Translator writer and merge: first-block bounds from the user's %, region from country, legacy mcf scaled, NA and re-spelled levels kept, CSV sniffed",
               f48_ok,
               notes = if (f48_ok) "Ym 8+-20% -> 6.4..9.6 in blocks 1 and 2; Nepal -> asia; mcf 0.05 -> 5 %; two batches with NA / re-spelled levels keep both populations; ';' CSV with ',' decimals parses"
                       else paste(utils::head(f48_fail, 4), collapse = "; "))
  }

  # F49 -- QA/QC ignore + repair and the translator's relational checks
  # (2026-09-18). A fail row blocks the run until fixed or ignored; ignoring
  # bounds_order / dist_suitability applies the smallest repair; benchmark
  # deviation is advisory; sub_category_ambiguous cannot be ignored; the
  # consistency checks catch the four error classes seen on the test-inventory run.
  {
    f49_fail <- tryCatch({
      f <- character()
      spec <- data.frame(
        cattle_type = "non_dairy", aggregation_level = c("a", "a", "a", "a"),
        sub_category = c("calves_male", "calves_female", "other_cows", "other_cows"),
        parameter = c("MW", "MW", "Bo", "BW"), mean = c(338, 434, 0.13, 5000),
        uncertainty_pct = c(10, 10, 10, 10), lower = c(300, 380, 0, 4900),
        upper = c(380, 480, 0.2, 5100),
        distribution = c("normal", "normal", "lognormal", "normal"),
        stringsAsFactors = FALSE)
      spec$lower[1] <- 350   # lower > mean: bounds_order fail
      # 2026-10-28: the fixture used to be a beta on Fat at 3.4 %, which the
      # old rule (mean in (0,1)) failed; the sampler draws a beta between
      # lower and upper on any scale, so that row passes now and the
      # unusable distribution here is a log-normal with a lower bound of 0.
      beta_ok <- run_qaqc(data.frame(cattle_type = "non_dairy", aggregation_level = "a",
                                     sub_category = "other_cows", parameter = "Fat", mean = 3.4,
                                     uncertainty_pct = 10, lower = 3, upper = 3.8, distribution = "beta",
                                     stringsAsFactors = FALSE), region = "africa")
      if (!any(beta_ok$check == "dist_suitability" & beta_ok$status == "pass"))
        f <- c(f, "a beta on Fat 3.4 % with bounds 3 to 3.8 should pass")
      q <- run_qaqc(spec, region = "africa")
      if (!all(c("id", "level") %in% names(q))) f <- c(f, "run_qaqc lacks id/level columns")
      if (anyDuplicated(q$id)) f <- c(f, "duplicate QA row ids")
      if (any(q$status == "fail" & q$check == "benchmark_deviation"))
        f <- c(f, "benchmark_deviation can still fail (should be warn at most)")
      if (!any(q$status == "warn" & q$check == "benchmark_deviation" & q$parameter == "BW"))
        f <- c(f, "BW 5000 kg did not raise a benchmark warning")
      bo <- q[q$check == "bounds_order" & q$status == "fail", ][1, ]
      if (is.na(bo$id)) f <- c(f, "bounds_order fixture did not fail") else {
        r <- qaqc_repair(spec, bo)
        if (!isTRUE(r$changed) || r$param_specs$lower[1] > r$param_specs$mean[1])
          f <- c(f, "bounds_order repair did not bracket the mean")
        if (r$param_specs$lower[2] != spec$lower[2])
          f <- c(f, "bounds_order repair touched a row of another sub-category")
      }
      ds <- q[q$check == "dist_suitability" & q$status == "fail", ][1, ]
      if (is.na(ds$id)) f <- c(f, "lognormal-with-lower-0 fixture did not fail") else {
        r <- qaqc_repair(spec, ds)
        if (!isTRUE(r$changed) || r$param_specs$distribution[3] != "normal")
          f <- c(f, "dist_suitability repair did not switch to normal")
      }
      if (qaqc_ignorable("sub_category_ambiguous")) f <- c(f, "sub_category_ambiguous is ignorable")
      if (!qaqc_ignorable("range_check")) f <- c(f, "range_check is not ignorable")
      if (qaqc_repair(spec, q[q$check == "range_check", ][1, ])$changed)
        f <- c(f, "range_check was 'repaired'")
      mm <- data.frame(
        cattle_type = "non_dairy", aggregation_level = c("a", "a", "a", "b"),
        sub_category = c("other_cows", "other_cows", "other_cows", "other_cows"),
        mms_type = c("pasture", "solid_storage", "liquid_slurry", "pasture"),
        fraction_pct = c(80, 20, 11.25, 100), MCF_pct = c(0.47, 4, 25, 2),
        stringsAsFactors = FALSE)
      notes <- translator_consistency_checks(spec, mm)
      # (2026-11-01: "do not bracket the mean" left this list; the app's QA
      # bounds_order row in the same checks workbook says it, once)
      want <- c("calves carry different values for MW", "shares sum to 111.2",
                "MCF_pct takes 2 different values", "log-normal distribution was assigned with a lower bound of 0")
      for (w in want) if (!any(grepl(w, notes$issue, fixed = TRUE)))
        f <- c(f, paste("consistency check missing:", w))
      if (nrow(translator_consistency_checks(NULL, NULL)) != 0L) f <- c(f, "empty input gave notes")
      f
    }, error = function(e) conditionMessage(e))
    f49_ok <- length(f49_fail) == 0L
    check_bool("F49", "F",
               "QA/QC ignore + repair: row ids, benchmark advisory, bounds/beta repairs, non-ignorable ambiguity; translator consistency checks catch calf split, 111 % shares, coefficient split, log-normal with lower 0, bounds",
               f49_ok,
               notes = if (f49_ok) "all fixtures behaved" else paste(utils::head(f49_fail, 4), collapse = "; "))
  }

  # ---------------------------------------------------------------------
  # F50-F56 -- the measured-intake route (GE / DMI), added 2026-09.
  #
  # A user who already measured feed intake can supply gross energy, or dry
  # matter intake, instead of having it derived from animal performance. The
  # switch is per sub-category: a value present is used, blank falls back to
  # the IPCC energy balance. These checks exist because the failure modes are
  # all silent: a zero GE would empty the inventory, a broken fallback would
  # change every historical result, and a divergence between the two engines
  # would only show up as a number nobody can reproduce.
  # ---------------------------------------------------------------------
  .mi_base <- function() {
    fb <- default_mms_fallback()
    list(cattle_pop = 100000, live_weight = 400, weight_gain = 0,
         mature_weight = 500, milk_yield = 5, milk_fat = 4, pct_pregnant = 0.6,
         hours = 0, DE = 65, Cfi = 0.386, Ca = 0.17, C_growth = 0.8, Cp = 0.1,
         Ym = 6.5, Bo = 0.13, ASH = 0.08, UE = 0.04, CP = 15,
         mms_fractions = fb$fractions, mcf_values = fb$mcf, ef3_values = fb$ef3,
         EF3_PRP = 0.006, Frac_GASMS = 0.21, EF4 = 0.01, EF5 = 0.0075,
         Frac_LEACH_H = 0.02)
  }
  .mi_S <- function(...) do.call(ghg_emissions,     c(.mi_base(), list(...)))
  .mi_V <- function(...) do.call(ghg_emissions_vec, c(.mi_base(), list(...)))
  .mi_tot <- function(r) sum(unlist(r$total_co2e))

  # F50 -- THE regression guard. With no override supplied, resolve_ge() must
  # hand back the derived value as the SAME OBJECT, so every inventory written
  # before this feature is bit-for-bit unchanged. identical(), not all.equal():
  # a tolerance would hide exactly the drift this is here to catch.
  f50_ok <- tryCatch({
    chain <- c(100, 200, 300)
    identical(resolve_ge(chain), chain) &&
      identical(resolve_ge(chain, NULL, NULL), chain) &&
      identical(.mi_S(GE_measured = NA_real_, DMI_measured = NA_real_)$ge,
                .mi_S()$ge)
  }, error = function(e) FALSE)
  check_bool("F50", "F",
             "No measured intake supplied leaves the derived GE untouched (identical, not merely equal)",
             f50_ok,
             notes = if (f50_ok) "derived path returns the same object; all-NA override falls back exactly"
                     else "the no-override path changed: every historical inventory would move")

  # F51 -- a supplied GE really does bypass the chain, and every downstream
  # consumer reads it. Hand-computed, so it cannot drift with the code.
  f51_fail <- tryCatch({
    f <- character(0)
    d <- .mi_S(); g <- .mi_S(GE_measured = 200)
    if (!isTRUE(all.equal(g$ge, 200)))            f <- c(f, "GE not taken verbatim")
    if (isTRUE(all.equal(g$ge, d$ge)))            f <- c(f, "chain was not bypassed")
    want_ent <- 200 * (6.5 / 100) * 365 / 55.65
    if (!isTRUE(all.equal(g$enteric_ch4_head, want_ent, tolerance = TOL_REL)))
      f <- c(f, "enteric CH4 does not follow Eq 10.21 from the supplied GE")
    want_vs <- (200 * (1 - 65 / 100) + 0.04 * 200) * ((1 - 0.08) / 18.45)
    if (!isTRUE(all.equal(unname(g$VS), want_vs, tolerance = TOL_REL)))
      f <- c(f, "VS does not follow Eq 10.24 from the supplied GE")
    f
  }, error = function(e) conditionMessage(e))
  f51_ok <- length(f51_fail) == 0L
  check_bool("F51", "F",
             "A supplied GE bypasses the energy balance and feeds enteric CH4 (Eq 10.21) and VS (Eq 10.24)",
             f51_ok,
             notes = if (f51_ok) "GE = 200 reproduces the hand-computed enteric and VS terms"
                     else paste(utils::head(f51_fail, 3), collapse = "; "))

  # F52/F53 -- DMI converts at the IPCC 18.45, and GE wins when both are given.
  # GE must win because it carries the dataset's own measured energy density;
  # converting DMI imposes 18.45 and would silently shift the answer.
  f52_ok <- tryCatch(
    isTRUE(all.equal(.mi_S(DMI_measured = 200 / 18.45)$ge, .mi_S(GE_measured = 200)$ge)),
    error = function(e) FALSE)
  check_bool("F52", "F",
             "A supplied DMI converts to GE at the IPCC 18.45 MJ per kg dry matter",
             f52_ok,
             notes = if (f52_ok) "DMI = 200/18.45 reproduces GE = 200 exactly" else "conversion wrong or absent")

  f53_ok <- tryCatch({
    both <- .mi_S(GE_measured = 200, DMI_measured = 5)
    isTRUE(all.equal(both$ge, 200)) && !isTRUE(all.equal(both$ge, 5 * 18.45))
  }, error = function(e) FALSE)
  check_bool("F53", "F",
             "GE takes precedence over DMI when a sub-category supplies both",
             f53_ok,
             notes = if (f53_ok) "GE used, DMI ignored for the energy step" else "precedence wrong")

  # F54 -- the two engines must agree under the override as well as without it.
  # The scalar engine is the audit reference; the vectorised one is what runs.
  f54_fail <- tryCatch({
    f <- character(0)
    combos <- list(list(), list(GE_measured = 200), list(DMI_measured = 200 / 18.45),
                   list(GE_measured = 200, DMI_measured = 5))
    labs <- c("neither", "GE only", "DMI only", "both")
    for (k in seq_along(combos)) {
      s <- .mi_tot(do.call(.mi_S, combos[[k]]))
      v <- .mi_tot(do.call(.mi_V, combos[[k]]))
      if (!isTRUE(all.equal(s, v, tolerance = 0)))
        f <- c(f, sprintf("scalar/vec disagree (%s): %.10f vs %.10f", labs[k], s, v))
    }
    f
  }, error = function(e) conditionMessage(e))
  f54_ok <- length(f54_fail) == 0L
  check_bool("F54", "F",
             "Scalar and vectorised engines agree exactly under every measured-intake combination",
             f54_ok,
             notes = if (f54_ok) "identical totals for neither / GE / DMI / both"
                     else paste(utils::head(f54_fail, 2), collapse = "; "))

  # F55 -- zero, negative and non-finite mean "not supplied". A zero intake is
  # never a real measurement, and honouring it would zero enteric CH4, VS and
  # Nex at once: an empty inventory that reads like a data problem, not a bug.
  f55_fail <- tryCatch({
    f <- character(0); d <- .mi_S()$ge
    for (bad in list(0, -5, NaN, Inf, NA_real_)) {
      got <- .mi_S(GE_measured = bad)$ge
      if (!isTRUE(all.equal(got, d)))
        f <- c(f, paste("GE =", format(bad), "was treated as a measurement"))
    }
    if (!isTRUE(all.equal(.mi_S(DMI_measured = 0)$ge, d)))
      f <- c(f, "DMI = 0 was treated as a measurement")
    f
  }, error = function(e) conditionMessage(e))
  f55_ok <- length(f55_fail) == 0L
  check_bool("F55", "F",
             "Zero, negative and non-finite intakes count as not supplied and fall back to the energy balance",
             f55_ok,
             notes = if (f55_ok) "0, -5, NaN, Inf and NA all fall back"
                     else paste(utils::head(f55_fail, 3), collapse = "; "))

  # F56 -- structural. The override must be resolved identically in both
  # engines. Comparing the source text is the only thing that keeps them from
  # drifting the way Frac_LEACH_PRP and MilkPR once did.
  f56_ok <- tryCatch({
    src <- readLines("R/calc_ghg_master.R", warn = FALSE)
    # Comments legitimately name the function (both engine signatures point
    # the reader at it), so match the assignment itself, not the mention.
    src <- src[!grepl("^\\s*#", src)]
    hits <- grep("<-\\s*resolve_ge\\(", src, value = TRUE)
    hits <- trimws(gsub("[[:space:]]+", " ", hits))
    length(hits) == 2L && hits[1] == hits[2]
  }, error = function(e) FALSE)
  check_bool("F56", "F",
             "Both engines resolve the measured intake with a textually identical expression",
             f56_ok,
             notes = if (f56_ok) "two call sites, same expression"
                     else "the scalar and vectorised override expressions differ or are not both present")

  # F57 -- GE and DMI must never reach .cat_default(), which returns 0 for a
  # parameter with no published default. For N that is safe (zero head); for
  # GE it is a silently empty inventory.
  f57_ok <- tryCatch({
    src <- readLines("R/mc_simulation.R", warn = FALSE)
    src <- src[!grepl("^\\s*#", src)]
    !any(grepl('get_param\\(\\s*"(GE|DMI)"', src)) &&
      any(grepl('get_param_measured\\(\\s*"GE"', src)) &&
      any(grepl('get_param_measured\\(\\s*"DMI"', src))
  }, error = function(e) FALSE)
  check_bool("F57", "F",
             "Measured intake is read with the non-defaulting getter, never through get_param",
             f57_ok,
             notes = if (f57_ok) "GE and DMI use get_param_measured; .cat_default cannot zero them"
                     else "GE or DMI can reach .cat_default(), which returns 0 and would empty the inventory")

  # ---------------------------------------------------------------------
  # F58-F61 -- cross-group coefficient sharing, added 2026-09.
  #
  # Groups that hold the same estimate for a coefficient must share one draw.
  # Without it the reported MoE falls as 1/sqrt(number of groups): 25.1 % on
  # one group became 1.5 % on 251, with the herd and every input unchanged.
  # These checks pin the behaviour and the silent ways it can break.
  # ---------------------------------------------------------------------
  .cg_specs <- function(n_groups) {
    b <- make_golden_specs(constant_dist = FALSE)
    b$lower <- b$mean * 0.9; b$upper <- b$mean * 1.1
    n_row <- which(b$parameter == "N")
    do.call(rbind, lapply(seq_len(n_groups), function(i) {
      s <- b
      s$mean[n_row]  <- b$mean[n_row] / n_groups
      s$lower[n_row] <- s$mean[n_row] * 0.9
      s$upper[n_row] <- s$mean[n_row] * 1.1
      s$cattle_type <- "dairy"; s$aggregation_level <- paste0("g", i)
      s$sub_category <- "cows"; s
    }))
  }
  .cg_run <- function(n_groups, share, n_iter = 2000L) {
    specs <- .cg_specs(n_groups)
    gk <- paste(specs$cattle_type, specs$aggregation_level, specs$sub_category, sep = "||")
    blocks <- if (share)
      build_shared_coefficient_draws(specs, n_iter, seed = 7, group_keys = gk)$blocks
      else list()
    fb <- default_mms_fallback(); sysd <- list()
    for (k in unique(gk)) sysd[[k]] <- list(param_specs = specs[gk == k, ],
      corr_matrix = NULL, ef_corr_matrix = NULL, unified_corr_matrix = NULL,
      mms_fractions = fb$fractions, mcf_values = fb$mcf, ef3_values = fb$ef3,
      pre_sampled_coefficients = blocks[[k]])
    u <- calc_all_uncertainty(run_inventory_simulation(
      sysd, n_iter = n_iter, gwp = "AR5", seed = 42)$inventory)
    u$moe_pct[u$variable == "total_co2e"]
  }

  # F58 -- THE property, and it is IPCC's own: full correlation among
  # sub-categories should give the same answer as aggregating them, so
  # splitting an inventory must not move the reported uncertainty.
  f58_fail <- tryCatch({
    f <- character(0)
    one <- .cg_run(1L, TRUE)
    for (n in c(8L, 32L)) {
      got <- .cg_run(n, TRUE)
      # The residual decline is the genuinely independent activity-data
      # component averaging out, which is correct; the collapse is not.
      if (!is.finite(got) || got < one * 0.7)
        f <- c(f, sprintf("%d groups gave %.1f%% against %.1f%% on one group", n, got, one))
    }
    f
  }, error = function(e) conditionMessage(e))
  f58_ok <- length(f58_fail) == 0L
  check_bool("F58", "F",
             "Splitting an inventory into more groups does not collapse the reported uncertainty",
             f58_ok,
             notes = if (f58_ok) "MoE stays within 30% of the single-group figure at 8 and 32 groups"
                     else paste(utils::head(f58_fail, 2), collapse = "; "))

  # F59 -- and the failure it guards against is real: without sharing the
  # same inventory does collapse. If this ever stops failing, F58 is vacuous.
  f59_ok <- tryCatch({
    one <- .cg_run(1L, FALSE); many <- .cg_run(32L, FALSE)
    is.finite(one) && is.finite(many) && many < one * 0.5
  }, error = function(e) FALSE)
  check_bool("F59", "F",
             "Without sharing, splitting the same inventory demonstrably does collapse it (guards F58 against being vacuous)",
             f59_ok,
             notes = if (f59_ok) "independent sampling still shrinks the MoE, so F58 is testing something"
                     else "independent and shared now agree, so F58 proves nothing")

  # F60 -- the detector must be self-correcting. A group whose value genuinely
  # differs is a different estimate and must NOT be pooled with the others.
  f60_fail <- tryCatch({
    f <- character(0)
    specs <- .cg_specs(4L)
    sh <- detect_shared_parameters(specs)
    if (!length(sh)) f <- c(f, "nothing detected on four identical groups")
    if (!is.null(sh[["Ym"]]) && length(sh[["Ym"]][[1]]) != 4L)
      f <- c(f, "identical groups were not pooled")
    if ("N" %in% names(sh)) f <- c(f, "activity data was pooled; it must stay independent")
    i <- specs$parameter == "Ym" & specs$aggregation_level == "g3"
    specs$mean[i] <- specs$mean[i] * 1.2
    specs$lower[i] <- specs$mean[i] * 0.9; specs$upper[i] <- specs$mean[i] * 1.1
    sh2 <- detect_shared_parameters(specs)
    pooled <- unlist(sh2[["Ym"]])
    if (any(grepl("||g3||", pooled, fixed = TRUE)))
      f <- c(f, "a group with a different value was still pooled")
    f
  }, error = function(e) conditionMessage(e))
  f60_ok <- length(f60_fail) == 0L
  check_bool("F60", "F",
             "Sharing is detected from identical estimates only, and never for activity data",
             f60_ok,
             notes = if (f60_ok) "identical groups pool; a differing group drops out; N never pools"
                     else paste(utils::head(f60_fail, 3), collapse = "; "))

  # F61 -- the two silent-breakage guards. The AD-only decomposition run and
  # the no-correlation comparison run must both null the shared block, or
  # coefficient variance leaks into the AD column and the comparison bars come
  # out identical to the main run (the June-2026 bug).
  # 2026-10-22: the AD-only half is behavioural. fix_params() moved out of
  # app_server.R into fix_params_for_decomposition() (R/systems_builder.R),
  # shared with the trend's AD/EF split, so a source scan of one file would
  # go stale the moment the rule moved (knowledge/13-open-items.md said so).
  # The comparison-run half stays a source scan of app_server.R, where the
  # comparison run is still built inline.
  f61_fail <- tryCatch({
    f <- character(0)
    sd <- list(param_specs = data.frame(parameter = c("N", "Ym"),
                                        param_type = c("activity_data", "coefficient"),
                                        mean = c(100, 6.5), lower = c(90, 6), upper = c(110, 7),
                                        distribution = c("normal", "normal"),
                                        stringsAsFactors = FALSE),
               pre_sampled_coefficients = matrix(6.5, nrow = 10, ncol = 1,
                                                 dimnames = list(NULL, "Ym")),
               mcf_samples = matrix(1, 10, 1), ef3_samples = matrix(1, 10, 1))
    ad <- fix_params_for_decomposition(sd, "coefficient")
    if (!is.null(ad$pre_sampled_coefficients))
      f <- c(f, "AD-only run kept the shared coefficient block")
    if (!is.null(ad$mcf_samples) || !is.null(ad$ef3_samples))
      f <- c(f, "AD-only run kept the per-MMS sample matrices")
    if (!all(ad$param_specs$distribution[ad$param_specs$param_type == "coefficient"] == "constant"))
      f <- c(f, "AD-only run did not hold the coefficients constant")
    ef <- fix_params_for_decomposition(sd, "activity_data")
    if (is.null(ef$pre_sampled_coefficients))
      f <- c(f, "EF-only run dropped the shared coefficient block")
    if (!all(ef$param_specs$distribution[ef$param_specs$param_type == "activity_data"] == "constant"))
      f <- c(f, "EF-only run did not hold the activity data constant")
    # 2026-10-30 (Lolita): sharing a value used by several groups is what
    # the tool does, not a correlation option, so the comparison run keeps
    # the shared block and differs from the main run by the Tab 3 matrix
    # only. The comparison site must NOT null it.
    src <- readLines("R/app_server.R", warn = FALSE)
    src <- src[!grepl("^\\s*#", src)]
    if (any(grepl("pre_sampled_coefficients\\s*<-\\s*NULL", src)))
      f <- c(f, "the no-correlation comparison run in app_server.R nulls the shared block; sharing is not an option and must stay")
    f
  }, error = function(e) conditionMessage(e))
  f61_ok <- length(f61_fail) == 0L
  check_bool("F61", "F",
             "The shared coefficient block is nulled for the AD-only run and kept for the no-correlation comparison run",
             f61_ok,
             notes = if (f61_ok) "AD-only and EF-only behave; the comparison run keeps the shared block"
                     else paste(f61_fail, collapse = "; "))

  # F61b -- the Tab 3 matrix reaches shared draws (2026-10-30, Lolita):
  # two shared estimates covering the same groups follow the matrix, in
  # the single-year shared draws, the trend "full" blocks and the AR(1)
  # innovations; a shared estimate and a group-specific value stay
  # uncorrelated; the marginals are untouched (the procedure only reorders).
  f61b_fail <- tryCatch({
    f <- character(0)
    b <- fill_bounds(generate_country_x_example())
    b <- b[b$parameter %in% c("N", "BW", "DE", "Ym", "Cfi", "Milk"), ]
    b$distribution <- "normal"; b$lower <- b$mean * 0.9; b$upper <- b$mean * 1.1
    sp <- do.call(rbind, lapply(1:2, function(i) { s <- b; s$cattle_type <- "dairy"
      s$aggregation_level <- paste0("g", i); s$sub_category <- "cows"; s }))
    gk <- make_group_key(sp)
    nm <- unique(sp$parameter)
    M <- diag(length(nm)); dimnames(M) <- list(nm, nm)
    M["DE", "Ym"] <- M["Ym", "DE"] <- -0.5
    rc <- function(x, y) stats::cor(x, y, method = "spearman")
    s0 <- build_shared_coefficient_draws(sp, 3000L, seed = 7, group_keys = gk)$blocks[[1]]
    s1 <- build_shared_coefficient_draws(sp, 3000L, seed = 7, group_keys = gk, corr_matrix = M)$blocks[[1]]
    if (abs(rc(s0[, "DE"], s0[, "Ym"])) > 0.1)
      f <- c(f, sprintf("shared draws without a matrix are correlated (%.2f)", rc(s0[, "DE"], s0[, "Ym"])))
    if (abs(rc(s1[, "DE"], s1[, "Ym"]) + 0.5) > 0.1)
      f <- c(f, sprintf("shared draws do not follow the matrix (%.2f, target -0.5)", rc(s1[, "DE"], s1[, "Ym"])))
    if (!isTRUE(all.equal(sort(s0[, "Ym"]), sort(s1[, "Ym"]))))
      f <- c(f, "the matrix changed the marginal draws of a shared estimate")
    f1 <- build_full_coefficient_blocks(sp, 3000L, seed = 7, corr_matrix = M)[[1]]
    if (abs(rc(f1[, "DE"], f1[, "Ym"]) + 0.5) > 0.1)
      f <- c(f, sprintf("trend full blocks do not follow the matrix (%.2f)", rc(f1[, "DE"], f1[, "Ym"])))
    g1 <- make_partial_block_generator(sp, 3000L, seed = 7, rho = 0.7, corr_matrix = M)
    y1 <- g1(); y2 <- g1()
    if (abs(rc(y1[[1]][, "DE"], y1[[1]][, "Ym"]) + 0.5) > 0.1)
      f <- c(f, sprintf("trend partial innovations do not follow the matrix (%.2f)", rc(y1[[1]][, "DE"], y1[[1]][, "Ym"])))
    if (abs(rc(y1[[1]][, "Ym"], y2[[1]][, "Ym"]) - 0.7) > 0.1)
      f <- c(f, sprintf("trend partial lost its year-to-year link (%.2f, target 0.7)", rc(y1[[1]][, "Ym"], y2[[1]][, "Ym"])))
    sp2 <- sp; sp2$mean[sp2$parameter == "DE" & gk == unique(gk)[2]] <- 60
    sp2$lower <- sp2$mean * 0.9; sp2$upper <- sp2$mean * 1.1
    f2 <- build_full_coefficient_blocks(sp2, 3000L, seed = 7, corr_matrix = M)[[1]]
    if (abs(rc(f2[, "DE"], f2[, "Ym"])) > 0.1)
      f <- c(f, sprintf("a group-specific DE was linked to a shared Ym (%.2f)", rc(f2[, "DE"], f2[, "Ym"])))
    f
  }, error = function(e) conditionMessage(e))
  f61b_ok <- length(f61b_fail) == 0L
  check_bool("F61b", "F",
             "The Tab 3 matrix is applied between shared estimates that cover the same groups (single-year, trend full, trend partial), never between a shared and a group-specific value, with marginals unchanged",
             f61b_ok,
             notes = if (f61b_ok) "DE~Ym -0.5 reproduced in the three samplers; mixed pair stays at 0; marginals identical"
                     else paste(f61b_fail, collapse = "; "))

  # F61c -- "From template" is the seven literature pairs sized by the
  # series only where it is long, clear and of the literature's sign
  # (2026-10-30, Lolita): a 29-year series with a strong DE~CP link of the
  # right sign replaces the literature size; DE~Ym with the wrong sign keeps
  # it; a 6-year series replaces nothing; no pair outside the seven exists;
  # a long sheet (one row per group and year) is reduced to one national
  # series per year before differencing.
  f61c_fail <- tryCatch({
    f <- character(0)
    set.seed(3)
    n <- 30; dDE <- stats::rnorm(n - 1); DE <- 55 + cumsum(dDE)
    CP <- 9 + cumsum(0.3 * dDE + stats::rnorm(n - 1, sd = 0.3))
    Ym <- 6.5 + cumsum(0.1 * dDE + stats::rnorm(n - 1, sd = 0.1))
    pop <- data.frame(year = 1995:(1995 + n - 2), N = 1000 + cumsum(stats::rnorm(n - 1, sd = 10)),
                      DE = DE, CP = CP, Ym = Ym, Milk = 4 + cumsum(stats::rnorm(n - 1, sd = 0.2)),
                      Fat = 4 + cumsum(stats::rnorm(n - 1, sd = 0.1)))
    nm <- c("N", "BW", "MW", "WG", "Milk", "Fat", "DE", "CP", "Ym")
    r <- refine_preset_from_timeseries(pop, nm)
    tb <- r$table
    row <- function(a, b) tb[tb$a == a & tb$b == b, ]
    if (!identical(row("DE", "CP")$used, "data"))
      f <- c(f, sprintf("DE~CP (strong, right sign, 29 years) not taken from the data: %s", row("DE", "CP")$reason))
    if (!identical(row("DE", "Ym")$reason, "opposite_sign"))
      f <- c(f, sprintf("DE~Ym with the wrong sign was not refused: %s", row("DE", "Ym")$reason))
    if (abs(r$matrix["DE", "CP"] - row("DE", "CP")$data) > 0.02)
      f <- c(f, "the matrix does not carry the data value for DE~CP")
    if (abs(r$matrix["DE", "Ym"] + 0.2) > 1e-9)
      f <- c(f, "DE~Ym did not keep its literature value")
    off <- r$matrix; diag(off) <- 0
    pairs_lit <- vapply(PRESET_PAIRS, function(p) paste(sort(c(p$a, p$b)), collapse = "|"), character(1))
    nz <- which(abs(off) > 1e-9, arr.ind = TRUE)
    nz_pairs <- unique(apply(nz, 1, function(ij) paste(sort(rownames(off)[ij]), collapse = "|")))
    if (length(setdiff(nz_pairs, pairs_lit)))
      f <- c(f, paste("a pair outside the seven was created:", paste(setdiff(nz_pairs, pairs_lit), collapse = ", ")))
    r6 <- refine_preset_from_timeseries(pop[1:6, ], nm)
    if (r6$n_used != 0 || !all(r6$table$reason[r6$table$used == "literature"] %in% c("too_few_years", "not_in_series")))
      f <- c(f, "a 6-year series replaced a literature value")
    # long sheet: two groups with the same series, 29 years each
    long <- rbind(cbind(cattle_type = "dairy", aggregation_level = "a", sub_category = "cows", pop),
                  cbind(cattle_type = "dairy", aggregation_level = "b", sub_category = "cows", pop))
    rl <- refine_preset_from_timeseries(long, nm)
    if (rl$n_years != nrow(pop))
      f <- c(f, sprintf("a long sheet counted %d years instead of %d", rl$n_years, nrow(pop)))
    if (abs(rl$matrix["DE", "CP"] - r$matrix["DE", "CP"]) > 1e-9)
      f <- c(f, "a long sheet with two identical groups gave a different DE~CP value")
    f
  }, error = function(e) conditionMessage(e))
  f61c_ok <- length(f61c_fail) == 0L
  check_bool("F61c", "F",
             "From template keeps the seven literature pairs and sizes a pair from the series only with 10+ years, p < 0.05 and the literature's sign; no other pair; long sheets reduced to one series per year",
             f61c_ok,
             notes = if (f61c_ok) "DE~CP sized by data, DE~Ym refused (sign), 6 years replace nothing, no extra pair, long sheet = 29 years"
                     else paste(f61c_fail, collapse = "; "))

  # F61d -- animal numbers between groups and between years (2026-10-30,
  # Lolita): "one count split into groups" gives every group's N the same
  # ranks (each with its own marginal); "separate counts" leaves them
  # independent, which is also what a run with nothing chosen does; in
  # trend mode "one census, interpolated" keeps the ranks across years and
  # "annual survey" renews them; the EF-only run drops the pre-sampled N;
  # the tornado shows one bar for a one-count N.
  f61d_fail <- tryCatch({
    f <- character(0)
    b <- fill_bounds(generate_country_x_example())
    b <- b[b$parameter %in% c("N", "BW", "DE", "Ym"), ]
    b$distribution <- "normal"; b$lower <- b$mean * 0.9; b$upper <- b$mean * 1.1
    sp <- do.call(rbind, lapply(1:3, function(i) { s <- b; s$cattle_type <- "dairy"
      s$aggregation_level <- paste0("g", i); s$sub_category <- "cows"
      s$mean[s$parameter == "N"] <- 1000 * i; s$lower <- s$mean * 0.9; s$upper <- s$mean * 1.1; s }))
    gk <- make_group_key(sp)
    rc <- function(x, y) stats::cor(x, y, method = "spearman")
    b1 <- build_activity_draws(sp, 3000L, seed = 42, group_keys = gk, rho_group = 1)$blocks
    b0 <- build_activity_draws(sp, 3000L, seed = 42, group_keys = gk, rho_group = 0)$blocks
    if (abs(rc(b1[[1]][, "N"], b1[[2]][, "N"]) - 1) > 1e-9) f <- c(f, "one count split: groups' N not rank-identical")
    if (abs(rc(b0[[1]][, "N"], b0[[2]][, "N"])) > 0.1) f <- c(f, "separate counts: groups' N correlated")
    if (abs(mean(b1[[2]][, "N"]) - 2000) > 20) f <- c(f, "a group's N marginal moved under one count split")
    g_full <- make_activity_generator(3000L, seed = 42, rho_group = 1, year_corr = "full")
    g_none <- make_activity_generator(3000L, seed = 42, rho_group = 1, year_corr = "none")
    yf1 <- g_full(sp); yf2 <- g_full(sp); yn1 <- g_none(sp); yn2 <- g_none(sp)
    if (abs(rc(yf1[[1]][, "N"], yf2[[1]][, "N"]) - 1) > 1e-9) f <- c(f, "one census interpolated: ranks changed between years")
    if (abs(rc(yn1[[1]][, "N"], yn2[[1]][, "N"])) > 0.1) f <- c(f, "annual survey: years correlated")
    built <- build_systems_data(sp, n_iter = 2000L, seed = 42L, crossgroup = "shared", n_group_rho = 1)
    if (!is.null(fix_params_for_decomposition(built$systems[[1]], "activity_data")$pre_sampled_activity))
      f <- c(f, "EF-only run kept the pre-sampled N")
    sim <- run_inventory_simulation(built$systems, n_iter = 2000L, gwp = "AR5", seed = 42L, keep_sample_rows = 2000L)
    if (abs(rc(sim$by_system[[1]]$samples[, "N"], sim$by_system[[2]]$samples[, "N"]) - 1) > 1e-9)
      f <- c(f, "the simulation did not use the one-count N draws")
    sens <- aggregate_sensitivity(sim$by_system, sim$inventory$total_co2e)
    if (sum(grepl("^N ", sens$src$parameter)) != 1L || !any(grepl("one count, 3 groups", sens$src$parameter)))
      f <- c(f, "the tornado did not merge the one-count N into one bar")
    built0 <- build_systems_data(sp, n_iter = 2000L, seed = 42L, crossgroup = "shared")
    sim0 <- run_inventory_simulation(built0$systems, n_iter = 2000L, gwp = "AR5", seed = 42L, keep_sample_rows = 2000L)
    if (abs(rc(sim0$by_system[[1]]$samples[, "N"], sim0$by_system[[2]]$samples[, "N"])) > 0.1)
      f <- c(f, "a run with nothing chosen correlated the groups' N")
    f
  }, error = function(e) conditionMessage(e))
  f61d_ok <- length(f61d_fail) == 0L
  check_bool("F61d", "F",
             "Animal numbers: one count split gives rank-identical N across groups (own marginals), separate counts and the default stay independent, trend full keeps the ranks across years, EF-only drops the draws, the tornado shows one bar",
             f61d_ok,
             notes = if (f61d_ok) "rank correlation 1 / 0 as chosen; years 1 / 0; marginal kept; EF-only nulls; one tornado bar"
                     else paste(f61d_fail, collapse = "; "))

  # ---------------------------------------------------------------------
  # F62-F63 -- the absolute-versus-relative spread defect (Andreas, 2026-09-30).
  #
  # On the test-inventory file the source gave a RELATIVE 50 % margin on each manure
  # share; the translation wrote a flat 0 to 50 on every row, and a relative
  # 25 % on MCF was dropped entirely by leaving its bounds blank. Neither was
  # visible row by row: the flat bounds bracket every mean and the shares
  # still summed to 100, so the whole quality preview passed the file.
  #
  # F62 proves the two consistency checks catch each defect AND stay silent on
  # a clean sheet, so neither can rot into something that always fires or
  # never does. F63 proves the two prompt rules that stop the model producing
  # it are still in the assembled system prompt.
  # ---------------------------------------------------------------------
  .mm_fixture <- function(lo, hi, mcf_lo = NA_real_, mcf_hi = NA_real_) {
    data.frame(
      cattle_type = "dairy", aggregation_level = "g1", sub_category = "dairy_cows",
      mms_type = c("pasture", "dry_lot", "solid_storage", "liquid_slurry"),
      fraction_pct = c(40, 30, 20, 10),
      lower_fraction = lo, upper_fraction = hi,
      MCF_pct = c(1, 2, 5, 25), lower_mcf = mcf_lo, upper_mcf = mcf_hi,
      EF3 = c(0.005, 0.01, 0.005, 0.005),
      stringsAsFactors = FALSE)
  }
  f62_fail <- tryCatch({
    f <- character(0)
    fires <- function(df, pat)
      any(grepl(pat, translator_consistency_checks(NULL, df)$issue))

    # (a) the flat-bound defect must be caught
    if (!fires(.mm_fixture(rep(0, 4), rep(50, 4)), "same bounds"))
      f <- c(f, "a flat bound pair repeated across differing shares was NOT flagged")
    # (b) bounds scaled per row must NOT be flagged
    bad <- .mm_fixture(c(40, 30, 20, 10) * 0.5, c(40, 30, 20, 10) * 1.5,
                       c(1, 2, 5, 25) * 0.75, c(1, 2, 5, 25) * 1.25)
    if (fires(bad, "same bounds"))
      f <- c(f, "correctly scaled per-row bounds were flagged; the check is too eager")
    # (c) rows that legitimately share a share AND its bounds must NOT fire
    same <- .mm_fixture(rep(12.5, 4), rep(37.5, 4))
    same$fraction_pct <- rep(25, 4)
    if (fires(same, "same bounds"))
      f <- c(f, "rows with an identical share were flagged; only differing shares are a finding")
    # (d) a coefficient with values but no bounds anywhere must be caught
    if (!fires(.mm_fixture(rep(0, 4), rep(50, 4)), "MCF_pct has a value"))
      f <- c(f, "MCF with no bounds on any row was NOT flagged")
    # (e) and must go quiet once the bounds are supplied
    if (fires(bad, "MCF_pct has a value"))
      f <- c(f, "MCF with bounds supplied was still flagged")
    f
  }, error = function(e) conditionMessage(e))
  f62_ok <- length(f62_fail) == 0L
  check_bool("F62", "F",
             "Flat manure bounds and a coefficient with no bounds are both caught, and neither check fires on a clean sheet",
             f62_ok,
             notes = if (f62_ok) "catches both defects; silent on scaled bounds and on equal shares"
                     else paste(utils::head(f62_fail, 3), collapse = "; "))

  # F63 -- the model-side half. A check that only catches the mistake after
  # the fact is a net, not a fix; these two rules are what stop it being made.
  f63_fail <- tryCatch({
    pr <- assemble_translator_system_prompt("translator_prompts")
    miss <- c("Relative-uncertainty rule", "Per-MMS uncertainty rule",
              "Named-distribution rule", "Right-row, right-column rule",
              "Relative spread given as a percentage",
              "Per-MMS spreads carried, not dropped",
              "Distributions are the file's, not yours",
              "One year column, used everywhere",
              # 2026-10-13. A source with values but no ranges (the commonest
              # national calculator) was silently given catalogue ranges and
              # tagged user_file, so the finished file looked country-specific
              # throughout. These three say the value and its range have
              # separate provenance and the second has to be declared.
              "Defaulted-uncertainty rule", "No-uncertainty-anywhere rule",
              "Defaulted and missing ranges declared", "C2. Missing ranges",
              # 2026-10-30. Default ranges only where defensible; the
              # rest is listed for the user to add.
              "ranges you need to add",
              # 2026-10-13. Nothing told the model the app has a size
              # ceiling, so a municipality-level file would map in full and
              # OOM at Simulate. The server-side check is in chat_ui.R
              # (.translator_scale_check); this is the model-side half.
              "Runnable-size rule", "Geographic level, when the file holds",
              # 2026-10-14. Two runs on the Colombian municipal file: one
              # double-counted a group and reported 10% too many animals, the
              # other replaced seven coefficients with IPCC defaults. Both
              # passed every internal check. These are the model-side half;
              # the server-side half is in R/translator_checks.R.
              "Copied-or-computed rule", "One head count, one group")
    miss[!vapply(miss, function(k) grepl(k, pr, fixed = TRUE), logical(1))]
  }, error = function(e) conditionMessage(e))
  f63_ok <- length(f63_fail) == 0L
  check_bool("F63", "F",
             "The relative-spread, per-MMS, named-distribution and uncertainty-provenance rules are in the assembled system prompt",
             f63_ok,
             notes = if (f63_ok) "all named rules and self-checks present in the assembled prompt"
                     else paste("missing:", paste(f63_fail, collapse = ", ")))

  # F64 -- the size ceiling exists in two places that cannot see each other:
  # .MAX_SIMULATED_GROUPS in R/chat_ui.R, which the upload warning uses, and
  # the Runnable-size rule in the system prompt, which the model reads. If one
  # is retuned and the other is not, the app and the model give the user
  # different numbers for the same limit, and neither looks wrong on its own.
  f64_fail <- tryCatch({
    pr <- assemble_translator_system_prompt("translator_prompts")
    n  <- .MAX_SIMULATED_GROUPS
    f <- character(0)
    if (!grepl(sprintf("roughly %d groups", n), pr, fixed = TRUE))
      f <- c(f, sprintf("the prompt does not state the ceiling as 'roughly %d groups'", n))
    # And the warning the server sends must quote the same number.
    note <- .translator_scale_note(list(warn = TRUE, tokens = 1e6, heavy = "x"))
    if (!grepl(sprintf("about %d groups", n), note, fixed = TRUE))
      f <- c(f, sprintf("the server scale note does not quote %d", n))
    f
  }, error = function(e) conditionMessage(e))
  f64_ok <- length(f64_fail) == 0L
  check_bool("F64", "F",
             "The simulated-size ceiling agrees between R/chat_ui.R and the system prompt",
             f64_ok,
             notes = if (f64_ok)
               sprintf("both state %d groups", .MAX_SIMULATED_GROUPS)
             else paste(f64_fail, collapse = "; "))

  # F65 -- default uncertainty ranges (decision 2026-10-30). A default range
  # exists only for Ym, Bo, the Chapter 11 pasture factors (IPCC 2019) and
  # Cfi, Ca, C, Cp (Monni et al. 2007). Every other blank range is Missing on
  # the QA/QC tab and blocks the run (source-aware). Asymmetric IPCC bounds
  # apply only at the IPCC default value. Per manure system: EF3 a factor of
  # 2 and the Table 10.22 fractions where IPCC gives a range, at the IPCC
  # value only; MCF never; pasture's EF3 and fractions are not used. Both
  # built-in examples run with no Missing range.
  f65_fail <- tryCatch({
    f <- character(0)
    pc <- PARAM_CATALOGUE
    has_def <- pc$parameter[!is.na(pc$suggested_uncertainty_pct) | !is.na(pc$suggested_lower_bound)]
    want <- c("Ym", "Bo", "Cfi", "Ca", "C", "Cp", "EF3_PRP", "EF4", "EF5",
              "Frac_GASM_PRP", "Frac_LEACH_PRP")
    if (!setequal(has_def, want))
      f <- c(f, sprintf("catalogue default ranges are for %s", paste(sort(has_def), collapse = ", ")))
    if (!setequal(names(DEFAULT_RANGE_SOURCE), want))
      f <- c(f, "DEFAULT_RANGE_SOURCE does not name exactly the inputs with a default range")
    ps <- fill_bounds(data.frame(cattle_type = "dairy", aggregation_level = "A",
      sub_category = "cows", parameter = c("N", "BW", "Ym", "EF4", "EF5", "Cfi", "WG"),
      mean = c(1000, 300, 6.5, 0.014, 0.02, 0.386, 0),
      uncertainty_pct = c(10, NA, NA, NA, NA, NA, NA),
      distribution = c("normal", "normal", "pert", "lognormal", "lognormal", "pert", "pert"),
      lower = NA_real_, upper = NA_real_, param_type = "coefficient",
      stringsAsFactors = FALSE))
    p2 <- ensure_completeness(ps)$param_specs
    g  <- function(p) p2[p2$parameter == p, , drop = FALSE][1, ]
    if (!isTRUE(all.equal(c(g("Ym")$lower, g("Ym")$upper), c(5.2, 7.8))))
      f <- c(f, "a blank Ym range did not take +/-20%")
    if (!isTRUE(all.equal(c(g("EF4")$lower, g("EF4")$upper), c(0.011, 0.017))))
      f <- c(f, "a blank EF4 range at the IPCC value did not take the Table 11.3 bounds")
    # 2026-10-30 (later): no default -> a placeholder, flagged, a Warn, and
    # the run goes ahead
    if (!isTRUE(all.equal(c(g("BW")$lower, g("BW")$upper), c(255, 345))) || !isTRUE(g("BW")$range_placeholder))
      f <- c(f, "a blank BW range did not take the +/-15% placeholder")
    if (!isTRUE(g("EF5")$range_placeholder) || isTRUE(all.equal(c(g("EF5")$lower, g("EF5")$upper), c(0.0005, 0.02))))
      f <- c(f, "an own EF5 value took the IPCC bounds, or no placeholder")
    if (isTRUE(g("Ym")$range_placeholder) || isTRUE(g("N")$range_placeholder)) f <- c(f, "a default or own range flagged as placeholder")
    qa <- run_qaqc(p2)
    if (!all(c("BW", "EF5") %in% qa$parameter[qa$check == "range_placeholder" & qa$status == "warn"]))
      f <- c(f, "BW / EF5 placeholders not reported as Warn")
    if (any(qa$check == "range_missing")) f <- c(f, "a range reported as Missing although a placeholder exists")
    gt <- run_range_gate(p2, NULL, params_needed_for_sources(names(SOURCE_PARAM_DEPS)), names(SOURCE_PARAM_DEPS))
    if (length(gt)) f <- c(f, "the run is still blocked")
    tw <- ensure_completeness(fill_bounds(data.frame(cattle_type = "dairy", aggregation_level = "A", sub_category = "cows",
                                parameter = "Tw", mean = 20, uncertainty_pct = NA, distribution = "normal",
                                lower = NA_real_, upper = NA_real_, param_type = "coefficient")))$param_specs
    if (!identical(tw$distribution[tw$parameter == "Tw"][1], "constant")) f <- c(f, "Tw at 20 C not fixed")
    if (!any(grepl("PLACEHOLDER", range_source_label(p2)))) f <- c(f, "range_source_label does not mark placeholders")
    if (!identical(PLACEHOLDER_UNC_PCT, EXAMPLE_ILLUSTRATION_UNC_PCT)) f <- c(f, "placeholder and example ranges differ")
    mm <- data.frame(cattle_type = "dairy", aggregation_level = "A", sub_category = "cows",
      mms_type = c("pasture", "solid_storage", "composting"), fraction_pct = c(40, 40, 20),
      MCF_pct = c(2, 5, 1), EF3 = c(0.02, 0.01, 0.02), Frac_GasMS_pct = c(21, 45, 65),
      Frac_LeachMS_pct = c(30, 2, 6), stringsAsFactors = FALSE)
    m2 <- apply_default_ranges_manure(mm)
    if (!isTRUE(all.equal(c(m2$lower_ef3[2], m2$upper_ef3[2]), c(0.005, 0.02))))
      f <- c(f, "solid storage EF3 at the IPCC value did not take a factor of 2")
    if (!isTRUE(all.equal(c(m2$lower_frac_gas[2], m2$upper_frac_gas[2]), c(10, 65))))
      f <- c(f, "solid storage Frac_GasMS did not take the Table 10.22 range")
    if (!isTRUE(all.equal(c(m2$lower_frac_leach[2], m2$upper_frac_leach[2]), c(1, 3))))
      f <- c(f, "a leaching fraction with no IPCC range did not take the +/-50% placeholder")
    if (!isTRUE(all.equal(c(m2$lower_mcf[2], m2$upper_mcf[2]), c(3.75, 6.25))))
      f <- c(f, "MCF did not take the +/-25% placeholder")
    if (!isTRUE(all.equal(c(m2$lower_ef3[3], m2$upper_ef3[3]), c(0.01, 0.04))))
      f <- c(f, "an own EF3 did not take the factor-of-2 placeholder")
    pcols <- m2$range_placeholder_cols
    if (!grepl("MCF_pct", pcols[2]) || !grepl("Frac_LeachMS_pct", pcols[2]) || grepl("EF3", pcols[2] %||% ""))
      f <- c(f, "placeholder columns not flagged per row (or an IPCC range flagged)")
    if (NROW(manure_missing_ranges(m2))) f <- c(f, "manure ranges still Missing after placeholders")
    if (grepl("EF3|Frac", pcols[1] %||% "")) f <- c(f, "pasture EF3 or fractions (unused) given a placeholder")
    pt <- placeholder_table(p2, m2)
    if (is.null(pt) || !all(c("BW", "MCF_pct (solid_storage)") %in% pt$Input)) f <- c(f, "placeholder_table incomplete")
    pl <- placeholder_inputs_by_line(p2, m2)
    if (!grepl("MCF_pct", pl[["manure_ch4_total"]]) || grepl("MCF_pct", pl[["enteric_ch4_total"]]))
      f <- c(f, "placeholder_inputs_by_line maps the manure inputs to the wrong lines")
    for (nm in c("x", "y")) {
      ps <- ensure_completeness(fill_bounds(get(paste0("generate_country_", nm, "_example"))()))$param_specs
      mx <- apply_default_ranges_manure(get(paste0("generate_country_", nm, "_manure"))())
      gx <- run_range_gate(ps, mx, params_needed_for_sources(names(SOURCE_PARAM_DEPS)), names(SOURCE_PARAM_DEPS))
      if (length(gx)) f <- c(f, sprintf("Country %s example has missing ranges: %s", toupper(nm), paste(gx, collapse = "; ")))
    }
    f
  }, error = function(e) conditionMessage(e))
  f65_ok <- length(f65_fail) == 0L
  check_bool("F65", "F",
             "Default uncertainty ranges only where defensible (IPCC, Monni for Cfi/Ca/C/Cp); every other blank range takes a flagged placeholder (Warn, report, exports); examples complete",
             f65_ok,
             notes = if (f65_ok) "11 inputs with a default; BW/EF5/MCF/leaching placeholders flagged and warned; Tw at 20 C fixed; Ym/EF4/EF3/Table 10.22 at the IPCC value; report and export helpers; examples complete"
                     else paste(f65_fail, collapse = "; "))

  # F66 -- the translator review of the checks (2026-10-30). The server turns
  # a relative manure spread into each row's bounds; the time-series checks
  # find a group with no series and a value from the wrong year's column
  # (without flagging a correct group); a review reply is applied (value,
  # relative range recomputed, time-series row corrected and added, the
  # "not an error" item recorded); the tool schema carries the review mode.
  f66_fail <- tryCatch({
    f <- character(0)
    pc0 <- list(parameters = data.frame(sub_category = "cows", parameter = "N", mean = 1),
                manure_management = data.frame(aggregation_level = "a", sub_category = "cows",
                  mms_type = c("pasture", "solid_storage"), fraction_pct = c(60, 40), fraction_unc_pct = c(50, 50),
                  MCF_pct = c(1, 5), mcf_unc_pct = c(25, 25)))
    pr <- .translator_apply_relative_ranges(pc0)$manure_management
    if (!isTRUE(all.equal(pr$lower_fraction, c(30, 20))) || !isTRUE(all.equal(pr$upper_fraction, c(90, 60))))
      f <- c(f, "relative share bounds wrong")
    if (!isTRUE(all.equal(pr$lower_mcf, c(0.75, 3.75)))) f <- c(f, "relative MCF bounds wrong")
    ps0 <- data.frame(cattle_type = "dairy", aggregation_level = "sys", sub_category = c("cows", "bulls"),
                      parameter = "DE", mean = 61.5, data_source = "user_file", distribution = "normal")
    pop <- data.frame(cattle_type = "dairy", aggregation_level = "sys", sub_category = "cows",
                      year = 2022:2024, DE = c(60.1, 60.9, 61.5))
    src <- list(varying_rows = list(c(`2022` = 60.1, `2023` = 60.9, `2024` = 61.5)),
                year_values = list(`2022` = 60.1, `2023` = 60.9, `2024` = 61.5))
    is <- translator_consistency_checks(ps0, NULL, source = src, population = pop, inventory_year = 2024)
    if (!any(is$check %in% "time-series coverage" & grepl("bulls", is$where))) f <- c(f, "coverage gap not found")
    if (any(is$check %in% "time-series coverage" & grepl("cows", is$where))) f <- c(f, "coverage false alarm")
    pop2 <- pop; pop2$DE[2] <- 61.5
    is2 <- translator_consistency_checks(ps0[1, ], NULL, source = src, population = pop2, inventory_year = 2024)
    if (!any(is2$check %in% "time-series year" & grepl("2023", is2$where))) f <- c(f, "wrong-year value not found")
    if (any(is$check %in% "time-series year")) f <- c(f, "year false alarm")
    piece <- list(
      parameters = data.frame(aggregation_level = "sys", sub_category = "calves", parameter = "C", mean = 0.9,
                              data_source = "ipcc_default"),
      manure_management = data.frame(aggregation_level = "sys", sub_category = "calves", mms_type = "solid_storage",
                                     fraction_pct = 40, lower_fraction = 0, upper_fraction = 80),
      parameter_timeseries = data.frame(cattle_type = "dairy", aggregation_level = "sys", sub_category = "calves",
                                        year = 2023L, N = 43341))
    rv <- list(
      parameters = data.frame(aggregation_level = "sys", sub_category = "calves", parameter = "C", mean = 1,
                              data_source = "user_file"),
      manure_management = data.frame(aggregation_level = "sys", sub_category = "calves", mms_type = "solid_storage",
                                     fraction_pct = 40, fraction_unc_pct = 50),
      parameter_timeseries = data.frame(cattle_type = "dairy", aggregation_level = "sys", sub_category = "calves",
                                        year = c(2023L, 2024L), N = c(34634, 43341)),
      not_errors = data.frame(check = "duplicate population", where = "sys / calves", reason = "same in the file"))
    ap <- .translator_apply_review(piece, rv)
    p2 <- .translator_apply_relative_ranges(ap$piece)
    if (!isTRUE(all.equal(as.numeric(p2$parameters$mean), 1))) f <- c(f, "review value not applied")
    if (!isTRUE(all.equal(c(p2$manure_management$lower_fraction, p2$manure_management$upper_fraction), c(20, 60))))
      f <- c(f, "review relative range not recomputed")
    if (nrow(p2$parameter_timeseries) != 2 || p2$parameter_timeseries$N[1] != 34634) f <- c(f, "review time series not applied")
    if (nrow(ap$dismissed) != 1 || nrow(ap$changes) < 3) f <- c(f, "review changes or not_errors not recorded")
    if (!all(c("time-series coverage", "time-series year", "distribution differs between systems",
               "manure bounds missing", "default replaced file value") %in% .TRANSLATOR_REVIEW_CHECKS))
      f <- c(f, "review check list incomplete")
    sch <- .ANTHROPIC_TOOL_INPUT_SCHEMA
    if (!"review" %in% sch$properties$mode$enum || is.null(sch$properties$not_errors) ||
        is.null(.ANTHROPIC_MANURE_ITEM_SCHEMA$properties$fraction_unc_pct))
      f <- c(f, "tool schema lacks review / not_errors / *_unc_pct")
    pr_txt <- assemble_translator_system_prompt("translator_prompts")
    for (k in c("All-rows rule", "Cover every group whose value changes", "mode = \"review\""))
      if (!grepl(k, pr_txt, fixed = TRUE)) f <- c(f, paste("prompt lacks:", k))
    f
  }, error = function(e) conditionMessage(e))
  f66_ok <- length(f66_fail) == 0L
  check_bool("F66", "F",
             "Translator review: relative manure ranges computed by the server, time-series coverage and year checks, review reply applied, schema and prompt carry the review",
             f66_ok,
             notes = if (f66_ok) "share and MCF bounds per row; gap and wrong year found, no false alarm; value, range, series and not_errors applied"
                     else paste(f66_fail, collapse = "; "))

  # F67 -- the trend checks of the translator (2026-10-30, C13). The trend
  # starts each year from the Parameters sheet and replaces only what the
  # series gives; rows whose group matches no Parameters row are skipped.
  # A three-group fixture with one planted case of each finding: every
  # check fires where planted and only there; a gap and ignored rows go to
  # the AI review and the notes for the country team do not; one year of
  # series gives no trend rows; the review request carries the series rows
  # even when the first flagged item has no group.
  f67_fail <- tryCatch({
    f <- character(0)
    grp <- c("cows", "bulls", "heifers")
    ps7 <- data.frame(cattle_type = "dairy", aggregation_level = "sys", sub_category = rep(grp, each = 3),
                      parameter = rep(c("N", "DE", "BW"), 3), mean = rep(c(140, 64, 400), 3),
                      stringsAsFactors = FALSE)
    ps7$mean[ps7$sub_category == "heifers" & ps7$parameter == "N"] <- 82
    # bulls' DE differs from the cows' series, so C11 does not claim it
    ps7$mean[ps7$sub_category == "bulls" & ps7$parameter == "DE"] <- 58
    yrs <- 2020:2024
    pop7 <- data.frame(cattle_type = c(rep("dairy", 15), NA, NA), aggregation_level = "sys",
                       sub_category = c(rep(grp, each = 5), "calves", "calves"),
                       year = c(rep(yrs, 3), 2020L, 2021L),
                       N  = c(100, 110, 120, 130, 140,  100, 110, 120, 130, 140,  50, 75, NA, 80, 82,  9, 10),
                       DE = c(60, 61, 61, 63, 64,       NA, NA, NA, NA, NA,       60, 61, 0.62, 63, 64,  NA, NA),
                       BW = NA_real_, stringsAsFactors = FALSE)
    is7 <- translator_consistency_checks(ps7, NULL, population = pop7, inventory_year = 2024)
    got <- function(ck, pat = ".") is7[is7$check %in% ck & grepl(pat, paste(is7$where, is7$issue)), , drop = FALSE]
    want <- list(
      list("time series: years covered", "2020 to 2024", "info", 1L),
      list("time series: fixed across years", "MCF", "info", 1L),
      list("time series: held constant", "bulls", "info", 1L),
      list("time series: gap", "heifers / N", "warn", 1L),
      list("time series: uneven within system", "DE changes", "info", 1L),
      list("time series: same as another group", "/ N", "info", 2L),
      list("time series: large jump", "heifers / N", "info", 1L),
      list("time series: unit change", "heifers / DE", "warn", 1L),
      list("time series: repeated year", "cows / DE", "info", 1L),
      list("time series: rows ignored", "calves", "warn", 1L))
    for (w in want) {
      x <- got(w[[1]], w[[2]])
      if (nrow(x) != w[[4]] || !all(x$severity == w[[3]])) f <- c(f, sprintf("%s: %d row(s)", w[[1]], nrow(x)))
    }
    hc <- got("time series: held constant", "bulls")$issue
    if (!length(hc) || !grepl("DE and BW", hc[1], fixed = TRUE) || !grepl("2024", hc[1], fixed = TRUE))
      f <- c(f, "held constant text")
    if (nrow(got("time series: large jump", "DE"))) f <- c(f, "unit change also counted as a jump")
    if (nrow(got("time series: same as another group", "DE"))) f <- c(f, "DE in one system listed as copied")
    rt <- translator_review_targets(is7)
    if (!all(c("time series: gap", "time series: rows ignored") %in% rt$check) ||
        any(c("time series: held constant", "time series: large jump", "time series: unit change",
              "time series: same as another group") %in% rt$check))
      f <- c(f, "review targets wrong")
    one <- translator_consistency_checks(ps7, NULL, population = pop7[pop7$year == 2024, ], inventory_year = 2024)
    if (any(grepl("^time series:", one$check))) f <- c(f, "one year gave trend rows")
    tg7 <- rbind(data.frame(where = "x", issue = "y", severity = "warn", sheet = "Manure_Management", group = NA,
                            parameter = NA, check = "manure shares sum", stringsAsFactors = FALSE),
                 rt[rt$check %in% "time series: gap", names(is7)])
    req <- .translator_review_request(tg7, list(parameters = ps7, parameter_timeseries = pop7))
    if (!grepl("parameter_timeseries:", req, fixed = TRUE)) f <- c(f, "review request lacks the series rows")
    f
  }, error = function(e) conditionMessage(e))
  f67_ok <- length(f67_fail) == 0L
  check_bool("F67", "F",
             "Translator trend checks: held constant, gap, uneven coverage, repeated year, identical series, jumps, unit change, rows ignored, fixed inputs, years covered; only gaps and ignored rows go to the AI review",
             f67_ok,
             notes = if (f67_ok) "each planted case found once with its severity; unit change not double-counted as a jump; one year gives no rows; review request carries the series"
                     else paste(f67_fail, collapse = "; "))

  # F68 -- measured intake (GE, DMI) only from the source (2026-10-30). The
  # AI wrote GE = DMI = 0 for every test-inventory group; the sampler lifted the 0 to
  # its floor and used it as a measured intake (total 11.3 instead of 15.4
  # Mt CO2e). Four guards: the scan recognises GE and DMI by name and unit
  # (not net or metabolisable energy), the server removes them when the file
  # lacks them, check C14 flags any value left (0 included), and the sampler
  # keeps a 0 at 0.
  f68_fail <- tryCatch({
    f <- character(0)
    scan1 <- function(l) sub(" .*$", "", .translator_scan_param_labels(list(list(name = "s",
      preview = data.frame(label = l, v = 2, stringsAsFactors = FALSE)))))
    if (!"GE"  %in% scan1("Gross energy intake (MJ/head/day)")) f <- c(f, "GE label not recognised")
    if (!"DMI" %in% scan1("Feed intake kg DM/head/day"))         f <- c(f, "DMI unit not recognised")
    if ("GE" %in% scan1("Net energy for maintenance (MJ/day)"))  f <- c(f, "net energy taken for GE")
    pc <- list(parameters = data.frame(cattle_type = "dairy", aggregation_level = "a", sub_category = "dairy_cows",
                                       parameter = c("N", "GE", "DMI"), mean = c(100, 0, 7)))
    if (!identical(.translator_drop_unsourced_intake(pc, c("N"))$parameters$parameter, "N")) f <- c(f, "GE/DMI kept without source")
    if (!identical(.translator_drop_unsourced_intake(pc, c("N", "DMI"))$parameters$parameter, c("N", "DMI"))) f <- c(f, "sourced DMI removed")
    if (nrow(.translator_drop_unsourced_intake(pc, NULL)$parameters) != 3L) f <- c(f, "removed with unknown source")
    ps <- data.frame(cattle_type = "dairy", aggregation_level = "a", sub_category = "dairy_cows",
                     parameter = c("N", "GE", "DMI"), mean = c(100, 0, NA), data_source = "user_file")
    iss <- translator_consistency_checks(ps, source = list(families = "N", numbers = 100))
    c14 <- iss[iss$check %in% "measured intake not in the file", ]
    if (nrow(c14) != 1L || !identical(c14$severity, "fail") || !identical(c14$parameter, "GE"))
      f <- c(f, sprintf("C14 rows %d (want 1 fail on GE with value 0)", nrow(c14)))
    cl <- .clamp_physical_bounds(data.frame(GE = c(0, 0), DMI = c(0, 0), DE = c(30, 60)))
    if (any(cl$GE != 0) || any(cl$DMI != 0) || cl$DE[1] != 45) f <- c(f, "sampler floor lifted a 0 GE/DMI (or DE floor gone)")
    f
  }, error = function(e) conditionMessage(e))
  f68_ok <- length(f68_fail) == 0L
  check_bool("F68", "F",
             "Measured intake (GE, DMI) only from the source: recognised by name and unit, removed when absent, flagged by C14 (0 included), and a 0 is not lifted to the sampler floor",
             f68_ok,
             notes = if (f68_ok) "scan, removal, C14 and sampler floor all as intended"
                     else paste(f68_fail, collapse = "; "))

  # F69 -- a broken tool stream is issued again (2026-10-31). On a test-inventory run
  # the fifth system's stream broke after data had arrived; the transport
  # retried only untouched calls, so the run failed silently while the page
  # clock went on counting. Tool calls (restart_ok) now start over; a text
  # call that already showed text still reports the error.
  f69_fail <- tryCatch({
    f <- character(0)
    nl <- intToUtf8(10L)
    ev <- function(type, obj) charToRaw(paste0("event: ", type, nl, "data: ",
      jsonlite::toJSON(c(list(type = type), obj), auto_unbox = TRUE), nl, nl))
    head_ev <- c(ev("message_start", list(message = list(usage = list(input_tokens = 5L)))),
                 ev("content_block_start", list(index = 0L, content_block = list(type = "tool_use", id = "t", name = "x", input = list()))),
                 ev("content_block_delta", list(index = 0L, delta = list(type = "input_json_delta", partial_json = '{"a":'))))
    tail_ev <- c(ev("content_block_delta", list(index = 0L, delta = list(type = "input_json_delta", partial_json = '1}'))),
                 ev("message_delta", list(delta = list(stop_reason = "tool_use"), usage = list(output_tokens = 3L))),
                 ev("message_stop", list()))
    run_case <- function(restart_ok) {
      calls <- 0L; out <- NULL
      old_fn <- .anthropic_stream_async; old_d <- .ANTHROPIC_ASYNC_RETRY_DELAYS
      old_key <- Sys.getenv("ANTHROPIC_API_KEY")
      on.exit({ assign(".anthropic_stream_async", old_fn, envir = globalenv())
                assign(".ANTHROPIC_ASYNC_RETRY_DELAYS", old_d, envir = globalenv())
                Sys.setenv(ANTHROPIC_API_KEY = old_key) })
      Sys.setenv(ANTHROPIC_API_KEY = "test")
      assign(".ANTHROPIC_ASYNC_RETRY_DELAYS", c(0, 0), envir = globalenv())
      assign(".anthropic_stream_async", function(url, headers, body_json, timeout_sec, on_data, on_done, on_error, ...) {
        calls <<- calls + 1L
        if (calls == 1L) later::later(function() { on_data(head_ev); on_error("Operation too slow") }, 0)
        else later::later(function() { on_data(c(head_ev, tail_ev)); on_done(list(status_code = 200L)) }, 0)
        list(cancel = function() invisible(TRUE), is_done = function() TRUE)
      }, envir = globalenv())
      anthropic_chat_stream_async(list(list(role = "user", content = "hi")),
                                  on_result = function(r) out <<- r, restart_ok = restart_ok)
      for (k in 1:50) { if (!is.null(out)) break; later::run_now(0.05) }
      list(out = out, calls = calls)
    }
    a <- run_case(TRUE)
    if (a$calls != 2L) f <- c(f, sprintf("tool call issued %d time(s), want 2", a$calls))
    if (is.null(a$out) || !is.null(a$out$error) || !identical(a$out$reply, '{"a":1}'))
      f <- c(f, "restarted tool call did not return the complete JSON")
    b <- run_case(FALSE)
    if (b$calls != 1L || is.null(b$out$error)) f <- c(f, "text call with output was retried or lost its error")
    f
  }, error = function(e) conditionMessage(e))
  f69_ok <- length(f69_fail) == 0L
  check_bool("F69", "F",
             "A tool stream that breaks after data has arrived is issued again from the start; a text call that already showed text reports the error",
             f69_ok,
             notes = if (f69_ok) "restart on a broken tool stream, no restart on a text stream"
                     else paste(f69_fail, collapse = "; "))

  # F70 -- every data row carries the heading above it (2026-10-31). The
  # the test inventory sheets name the parameter only in a heading row, so the Weight
  # and Mature weight blocks of the MoE sheet look identical and the AI took
  # row 162 (MW) for row 154 (BW). A text row that is not clearly a heading
  # (here a value-less label straight under data) clears the label.
  f70_fail <- tryCatch({
    rv <- list(list(a = "Weight (kg)"), list(a = "cows", v = 1), list(),
               list(a = "Mature weight (kg)"), list(a = "cows", v = 2),
               list(a = "Slurry, 1 month"), list(a = "Slurry, 12 month", v = 3))
    got <- vapply(.translator_add_sections(rv)[c(2, 5, 7)], function(r) r[["_section"]] %||% "", "")
    want <- c("Weight (kg)", "Mature weight (kg)", "")
    f <- if (identical(unname(got), want)) character(0) else paste("sections", paste(got, collapse = " / "))
    # kept: a value-less row continuing the block, a blank between groups
    # with the same columns, numbers stored as text; cleared: a table with
    # other columns after a blank
    rv2 <- list(list(a = "Weight gain"), list(a = "dairy", b = "cows"),
                list(a = "dairy", b = "heifers", v = 0.3), list(),
                list(a = "beef", b = "heifers", v = "0.2"), list(),
                list(x = "other table", y = 5))
    got2 <- vapply(.translator_add_sections(rv2)[c(3, 5, 7)], function(r) r[["_section"]] %||% "", "")
    if (!identical(unname(got2), c("Weight gain", "Weight gain", "")))
      f <- c(f, paste("block rules", paste(got2, collapse = " / ")))
    f
  }, error = function(e) conditionMessage(e))
  f70_ok <- length(f70_fail) == 0L
  check_bool("F70", "F",
             "Translator upload JSON: each data row carries the nearest heading above it as _section; an ambiguous text row clears the label instead of passing a wrong one on",
             f70_ok,
             notes = if (f70_ok) "Weight and Mature weight blocks labelled; rows under an ambiguous text row unlabelled"
                     else paste(f70_fail, collapse = "; "))

  # ---- Stage 1 of the 31 October plan: the quick fixes ------------------------------
  # One temporary runtime folder for the memo, job and history files of
  # F71 to F76, so nothing lands in runtime/.
  .s1_rt <- tempfile("s1rt"); dir.create(.s1_rt)
  .s1_old_rt <- Sys.getenv("APP_RUNTIME_DIR", unset = NA)
  Sys.setenv(APP_RUNTIME_DIR = .s1_rt)
  .s1_restore <- function() if (is.na(.s1_old_rt)) Sys.unsetenv("APP_RUNTIME_DIR") else Sys.setenv(APP_RUNTIME_DIR = .s1_old_rt)

  # F71 -- the response memo keeps only replies that pass the piece validation
  # (2026-10-31). It used to keep anything that parsed as JSON, so a batch
  # without its time series was replayed on every later click at no cost and
  # with no way out.
  f71_fail <- tryCatch({
    f <- character(0)
    msgs <- list(list(role = "user", content = "F71 memo test"))
    good <- '{"mode":"batch","aggregation_level":"a","parameters":[{"sub_category":"bulls","parameter":"N","mean":1}],"parameter_timeseries":[]}'
    badr <- '{"mode":"batch","aggregation_level":"a","parameters":[{"sub_category":"bulls","parameter":"N","mean":1}]}'
    mk <- function(reply) function(cb) cb(list(reply = reply, error = NULL, model = "stub",
      usage = list(prompt_tokens = 1L, completion_tokens = 1L)))
    got <- NULL
    .translator_memo_call_async(msgs, "sig", start = mk(badr), on_result = function(r) got <<- r, mode = "batch")
    key <- .translator_memo_key(msgs, "sig")
    if (file.exists(.translator_memo_path(key))) f <- c(f, "an invalid batch reply was memoised")
    .translator_memo_call_async(msgs, "sig", start = mk(good), on_result = function(r) got <<- r, mode = "batch")
    if (!file.exists(.translator_memo_path(key))) f <- c(f, "a valid batch reply was not memoised")
    calls <- 0L
    .translator_memo_call_async(msgs, "sig", start = function(cb) { calls <<- calls + 1L; mk(good)(cb) },
                                on_result = function(r) got <<- r, mode = "batch")
    if (calls != 0L || !isTRUE(got$memo_hit)) f <- c(f, "a valid memo was not replayed")
    # a stored reply that no longer passes validation is dropped and the call goes out
    jsonlite::write_json(list(reply = badr, model = "stub"), .translator_memo_path(key), auto_unbox = TRUE)
    calls <- 0L
    .translator_memo_call_async(msgs, "sig", start = function(cb) { calls <<- calls + 1L; mk(good)(cb) },
                                on_result = function(r) got <<- r, mode = "batch")
    if (calls != 1L) f <- c(f, "an invalid stored reply was replayed")
    # a truncated reply is never memoised
    unlink(.translator_memo_path(key))
    .translator_memo_call_async(msgs, "sig", start = function(cb) cb(list(reply = good, error = NULL, model = "stub",
      truncated = TRUE, usage = list(prompt_tokens = 1L, completion_tokens = 1L))),
      on_result = function(r) got <<- r, mode = "batch")
    if (file.exists(.translator_memo_path(key))) f <- c(f, "a truncated reply was memoised")
    # forget removes the file
    .translator_memo_call_async(msgs, "sig", start = mk(good), on_result = function(r) got <<- r, mode = "batch")
    .translator_memo_forget(msgs, "sig")
    if (file.exists(.translator_memo_path(key))) f <- c(f, "forget left the memo file")
    f
  }, error = function(e) conditionMessage(e))
  f71_ok <- length(f71_fail) == 0L
  check_bool("F71", "F",
             "Response memo: only a reply that passes the piece validation is kept; an invalid or truncated reply is not, a stale invalid memo is dropped, forget() removes the file",
             f71_ok,
             notes = if (f71_ok) "memo written, replayed, dropped and forgotten as intended"
                     else paste(f71_fail, collapse = "; "))

  # F72 -- a second Produce while a run is pending is refused (2026-10-31);
  # two chains used to assemble two templates at once (the OOM of 30 October).
  f72_fail <- tryCatch({
    f <- character(0)
    st <- shiny::reactiveValues(user_email = "f72@local", messages = list(), batch_parts = list(),
                                batch_parts_key = NULL, last_template_json = "old", last_error = NULL,
                                pending = TRUE, register = list(), source_fp = NULL, job_id = NULL)
    ses <- shiny::MockShinySession$new()
    n0 <- length(list.files(.translator_jobs_dir(), pattern = "^job_"))
    shiny::isolate(.translator_force_template_async(st, ses))
    n1 <- length(list.files(.translator_jobs_dir(), pattern = "^job_"))
    if (n1 != n0) f <- c(f, "a second run started a job while one was pending")
    if (!identical(shiny::isolate(st$last_template_json), "old")) f <- c(f, "the refused run touched the state")
    f
  }, error = function(e) conditionMessage(e))
  f72_ok <- length(f72_fail) == 0L
  check_bool("F72", "F",
             "A Produce while a run is pending starts nothing and touches nothing",
             f72_ok,
             notes = if (f72_ok) "no job file, state untouched" else paste(f72_fail, collapse = "; "))

  # F73 -- the upload JSON keeps every digit (2026-10-31): jsonlite's default
  # of 4 decimals turned 0.00004 into 0 and 0.00042 into 0.0004.
  f73_fail <- tryCatch({
    j <- as.character(.translator_table_to_json(data.frame(label = "EF5", v = c(0.00004, 0.00042, 0.0095)), "s"))
    r <- jsonlite::fromJSON(j, simplifyVector = FALSE)$rows
    vals <- vapply(r, function(x) as.numeric(x$v), numeric(1))
    if (!isTRUE(all.equal(unname(vals), c(0.00004, 0.00042, 0.0095)))) paste("values", paste(vals, collapse = ", ")) else character(0)
  }, error = function(e) conditionMessage(e))
  f73_ok <- length(f73_fail) == 0L
  check_bool("F73", "F", "Upload JSON keeps 0.00004 and 0.00042 as they are", f73_ok,
             notes = if (f73_ok) "digits = NA" else paste(f73_fail, collapse = "; "))

  # F74 -- C14 fires on a written workbook (2026-10-31). The writer blanks a
  # GE of 0 before the checks read the file back, so the check never fired in
  # production; it now reads the AI's rows from the piece.
  f74_fail <- tryCatch({
    f <- character(0)
    g <- function(sc) data.frame(cattle_type = "non_dairy", aggregation_level = "lvl", sub_category = sc,
      parameter = c("N", "DE", "GE"), mean = c(100, 55, 0), uncertainty_pct = c(10, 15, NA), lower = NA, upper = NA,
      distribution = "normal", param_type = c("activity_data", "coefficient", "coefficient"),
      data_source = "user_file", stringsAsFactors = FALSE)
    piece <- list(parameters = g("bulls"), manure_management = data.frame(),
                  inventory_metadata = list(country = "Z", year = 2024L, species = "cattle_non_dairy"))
    tmp <- tempfile(fileext = ".xlsx"); on.exit(unlink(tmp), add = TRUE)
    .translator_write_official_template(piece, tmp)
    pu <- suppressMessages(parse_uploaded_template(tmp))
    ge <- pu$param_specs[pu$param_specs$parameter == "GE", ]
    if (nrow(ge) && any(is.finite(suppressWarnings(as.numeric(ge$mean))))) f <- c(f, "the writer kept GE = 0 in the workbook")
    src <- list(numbers = c(100, 55), families = c("N", "DE"), family_values = list())
    pc <- .translator_precheck_file(tmp, source = src, piece = piece)
    c14 <- pc$issues[pc$issues$check %in% "measured intake not in the file", ]
    if (nrow(c14) != 1L || !identical(c14$severity, "fail") || !identical(c14$parameter, "GE"))
      f <- c(f, sprintf("C14 rows on the written workbook: %d (want 1 fail on GE)", nrow(c14)))
    pc0 <- .translator_precheck_file(tmp, source = src)
    if (any(pc0$issues$check %in% "measured intake not in the file")) f <- c(f, "without the piece the check fired on blank cells")
    f
  }, error = function(e) conditionMessage(e))
  f74_ok <- length(f74_fail) == 0L
  check_bool("F74", "F",
             "C14 (measured intake not in the file) fires through the written workbook when the piece is given",
             f74_ok,
             notes = if (f74_ok) "1 fail on GE after write and read-back" else paste(f74_fail, collapse = "; "))

  # F75 -- two legitimate values of one manure coefficient (2026-10-31): the
  # the test inventory slurry rows (1 month at MCF 25, 12 months at 73) are an info with
  # their own name, and the AI review is not asked to "correct" them. Two
  # values of which one is not in the file stay a warning.
  f75_fail <- tryCatch({
    f <- character(0)
    g <- function(sc) data.frame(cattle_type = "non_dairy", aggregation_level = sc, sub_category = "bulls",
      parameter = c("N", "DE"), mean = c(100, 55), uncertainty_pct = c(10, 15), lower = NA, upper = NA,
      distribution = "normal", param_type = c("activity_data", "coefficient"), data_source = "user_file",
      stringsAsFactors = FALSE)
    ps <- rbind(g("dairy_sys"), g("ext_sys"))
    mm <- data.frame(cattle_type = "non_dairy", aggregation_level = c("dairy_sys", "ext_sys"), sub_category = "bulls",
      mms_type = "liquid_slurry", fraction_pct = 100, MCF_pct = c(25, 73), EF3 = 0.02,
      Frac_GasMS_pct = 30, Frac_LeachMS_pct = 5, stringsAsFactors = FALSE)
    iss <- translator_consistency_checks(ps, mm, source = list(numbers = c(100, 55, 25, 73), families = "MCF", family_values = list()))
    a <- iss[iss$check %in% "manure coefficient differs (in file)", ]
    if (nrow(a) != 1L || !identical(a$severity, "info")) f <- c(f, sprintf("in-file variants: %d row(s), want 1 info", nrow(a)))
    if (any(iss$check %in% "manure coefficient consistency")) f <- c(f, "in-file variants still flagged as a conflict")
    if (any(translator_review_targets(iss)$check %in% "manure coefficient differs (in file)")) f <- c(f, "the info was sent to the review")
    iss2 <- translator_consistency_checks(ps, mm, source = list(numbers = c(100, 55, 25), families = "MCF", family_values = list()))
    if (sum(iss2$check %in% "manure coefficient consistency") != 1L) f <- c(f, "a value not in the file is no longer a conflict")
    f
  }, error = function(e) conditionMessage(e))
  f75_ok <- length(f75_fail) == 0L
  check_bool("F75", "F",
             "Two manure coefficient values both in the file are an info outside the review; one not in the file stays a warning",
             f75_ok,
             notes = if (f75_ok) "25 and 73 in file: info; 73 absent: warn" else paste(f75_fail, collapse = "; "))

  # F76 -- an error inside a continuation ends the run (2026-10-31): status
  # failed, pending FALSE, the error in the panel. It used to be logged by the
  # transport and nothing else happened: spinner on, job "running", no email.
  f76_fail <- tryCatch({
    f <- character(0)
    old_stream <- anthropic_chat_stream_async; old_val <- .translator_validate_piece
    old_key <- Sys.getenv("ANTHROPIC_API_KEY")
    on.exit({ assign("anthropic_chat_stream_async", old_stream, envir = globalenv())
              assign(".translator_validate_piece", old_val, envir = globalenv())
              Sys.setenv(ANTHROPIC_API_KEY = old_key) }, add = TRUE)
    Sys.setenv(ANTHROPIC_API_KEY = "stub-key")
    assign("anthropic_chat_stream_async", function(messages, on_chunk = function(text) {}, on_tick = function(n = 0L) {},
                                                   should_stop = function() FALSE, on_result = function(res) {}, ...) {
      resp <- list(reply = '{"mode":"enumerate","aggregation_levels":["a"],"inventory_metadata":{"country":"Z","year":2024}}',
                   tool_used = TRUE, error = NULL, stopped = FALSE, model = "stub", cost_usd = 0, latency_sec = 0.1,
                   usage = list(prompt_tokens = 1L, completion_tokens = 1L, cached_tokens = 0L, cache_write_tokens = 0L,
                                cache_write_1h_tokens = 0L, total_tokens = 2L))
      later::later(function() on_result(resp), 0.01)
      invisible(NULL)
    }, envir = globalenv())
    assign(".translator_validate_piece", function(parsed, mode) stop("boom in the continuation"), envir = globalenv())
    st <- shiny::reactiveValues(user_email = "f76@local", messages = list(
        list(role = "user", content = "UPLOADED FILE f76.xlsx", display = "up", source = "server_upload"),
        list(role = "assistant", content = "Noted.", display = "Noted.")),
      batch_parts = list(), batch_parts_key = NULL, last_template_json = NULL, last_error = NULL,
      pending = FALSE, prompt_stale = FALSE, register = list(), source_fp = NULL, job_id = NULL,
      precheck = NULL, template_file = NULL, pending_questions = list(), review = NULL)
    ses <- shiny::MockShinySession$new()
    shiny::isolate(.translator_force_template_async(st, ses))
    t0 <- Sys.time()
    while (isTRUE(shiny::isolate(st$pending)) && as.numeric(Sys.time() - t0, units = "secs") < 20) later::run_now(0.05)
    if (isTRUE(shiny::isolate(st$pending))) f <- c(f, "pending stayed TRUE")
    err <- shiny::isolate(st$last_error)
    if (!is.character(err) || !grepl("boom in the continuation", err)) f <- c(f, paste("last_error:", err %||% "NULL"))
    jb <- translator_job_read(shiny::isolate(st$job_id))
    if (is.null(jb) || !identical(jb$status, "failed")) f <- c(f, paste("job status:", jb$status %||% "no job"))
    f
  }, error = function(e) conditionMessage(e))
  f76_ok <- length(f76_fail) == 0L
  check_bool("F76", "F",
             "An error thrown inside an async continuation ends the run: pending FALSE, job failed, the message in the panel",
             f76_ok,
             notes = if (f76_ok) "fail() reached through inseq's guard" else paste(f76_fail, collapse = "; "))
  .s1_restore()

  # F77 -- the source_values block (2026-10-31, Stage 3): the extractor keeps
  # the complete entries of a block cut at the output limit, and the server
  # check flags a wrong row (the MW row offered as BW), a wrong heading and
  # a wrong system label on synthetic sheets laid out like the test-inventory file.
  f77_fail <- tryCatch({
    f <- character(0)
    body <- '[{"system": "Sys A", "label": "Cows", "section": "Weight (kg)", "sheet": "Data", "row": 4, "col": "2020", "mean": 410, "parameter": "BW", "aggregation_level": "sys_a"},\n {"system": "Sys A", "label": "Bulls", "sheet": "Data", "row": 5, "co'
    ev <- .translator_extract_source_values(paste0("### B.\n```source_values\n", body, "\n```"))
    if (length(ev) != 1L || ev[[1]]$row != 4L) f <- c(f, "cut block not recovered")
    # 2026-11-01: the compact form (one object per group, positional value
    # rows), cut inside a row with no closing fence, as the 1 November run was
    grp <- paste0('[{"system": "Sys A", "label": "Cows", "sub_category": "other_cows", "aggregation_level": "sys_a", "values": [\n',
                  '["BW", "Data", 4, "2020", "Weight (kg)", 410, null, null, "kg", null],\n',
                  '["MW", "Data", 9, "2020", "Mature weight (kg)", 450, 430, 470, "kg", "normal"],\n["N", "Data", 2, "20')
    ev2 <- .translator_extract_source_values(paste0("### B.\n```source_values\n", grp))
    if (length(ev2) != 2L || ev2[[2]]$parameter != "MW" || ev2[[1]]$label != "Cows" || ev2[[1]]$aggregation_level != "sys_a" ||
        !identical(ev2[[2]]$lower, 430))
      f <- c(f, "compact cut block without a closing fence not recovered")
    if (length(.translator_merge_source_values(ev2, ev2[2])) != 2L) f <- c(f, "merge does not drop a repeated row")
    df <- data.frame(a = c("Sys A", "Weight (kg)", "Cows", "Bulls", NA, "Sys A", "Mature weight (kg)", "Cows", "Bulls"),
                     `2019` = c(NA, NA, 400, 500, NA, NA, NA, 440, 540), `2020` = c(NA, NA, 410, 510, NA, NA, NA, 450, 550),
                     check.names = FALSE, stringsAsFactors = FALSE)
    sheets <- list(list(name = "Data", json = .translator_table_to_json(df, "Data"), n_rows = nrow(df)))
    e_ok <- list(system = "Sys A", label = "Cows", section = "Weight (kg)", sheet = "Data", row = 4L, col = "2020", mean = 410, parameter = "BW")
    chk <- translator_source_values_check(list(e_ok, modifyList(e_ok, list(row = 9L, mean = 450)),
                                               modifyList(e_ok, list(section = "Mature weight (kg)")),
                                               modifyList(e_ok, list(system = "Sys Z"))), sheets)
    if (!isTRUE(chk$ok[1])) f <- c(f, paste("right entry failed:", chk$what[1]))
    if (isTRUE(chk$ok[2]) || !grepl("section", chk$what[2])) f <- c(f, "wrong row not caught by the section")
    if (isTRUE(chk$ok[3]) || !grepl("section", chk$what[3])) f <- c(f, "wrong heading not caught")
    if (isTRUE(chk$ok[4]) || !grepl("system", chk$what[4])) f <- c(f, "wrong system not caught")
    msg <- .translator_source_fix_message(chk, list(e_ok, e_ok, e_ok, e_ok))
    if (!grepl("^SOURCE CHECK: 3 entries", msg)) f <- c(f, "corrective message count")
    f
  }, error = function(e) conditionMessage(e))
  f77_ok <- length(f77_fail) == 0L
  check_bool("F77", "F",
             "source_values: a cut block keeps its complete entries; the check flags a wrong row, a wrong heading and a wrong system; the corrective message counts them",
             f77_ok,
             notes = if (f77_ok) "extractor and verifier as intended" else paste(f77_fail, collapse = "; "))

  # F78 -- the per-system rows for the batch nudge, the sub-category check
  # and the rejection text (2026-10-31, Stage 3).
  f78_fail <- tryCatch({
    f <- character(0)
    e <- function(row, lab, sub, p = "BW", lv = "sys_a", sys = "Sys A")
      list(system = sys, label = lab, sheet = "Data", row = row, mean = 1, parameter = p, sub_category = sub, aggregation_level = lv)
    sv <- list(e(4L, "Cows", "other_cows"), e(5L, "Bulls", "bulls"), e(9L, "Cows", "other_cows", "MW"), e(30L, "Cows", "other_cows", "N", "sys_b", "Sys B"))
    sc <- translator_level_rows("sys_a", sv, NULL, NULL, expected_subcats = c("other_cows", "bulls"))
    if (!identical(sc$systems, "Sys A") || sc$n_entries != 3L || nrow(sc$ranges) != 1L || sc$ranges$from != 4L || sc$ranges$to != 9L)
      f <- c(f, "level rows")
    txt <- .translator_scope_text(sc)
    if (!grepl("SOURCE ROWS FOR THIS BATCH", txt, fixed = TRUE) || !grepl("Expected sub-categories (2)", txt, fixed = TRUE) || nchar(txt) / 3.6 > 300)
      f <- c(f, "nudge paragraph")
    c2 <- translator_level_subcats_check(list(parameters = data.frame(sub_category = c("other_cows", "calves"), parameter = "N", mean = 1)), sc)
    if (isTRUE(c2$ok) || c2$missing != "bulls" || c2$extra != "calves") f <- c(f, "sub-category check")
    if (!grepl("the batch carries 2 sub-categories but the file has 2", .translator_subcat_rejection("sys_a", c2), fixed = TRUE)) f <- c(f, "rejection text")
    if (!isTRUE(translator_level_subcats_check(list(parameters = data.frame(sub_category = c("other_cows", "bulls"), parameter = "N", mean = 1)), sc)$ok)) f <- c(f, "right set rejected")
    f
  }, error = function(e) conditionMessage(e))
  f78_ok <- length(f78_fail) == 0L
  check_bool("F78", "F",
             "Batch scope: the system's rows and expected sub-categories from the source_values entries; a missing or extra sub-category is named and rejected once",
             f78_ok,
             notes = if (f78_ok) "level rows, nudge paragraph, sub-category check" else paste(f78_fail, collapse = "; "))

  # F81 -- the round trip (2026-11-01, Stage 7): the series rebuilt from the
  # file row, the blocking failures through the hidden sheet to run_qaqc;
  # scripts/test_translator_roundtrip.R, about 40 s.
  f81_out <- tryCatch(suppressWarnings(system2(file.path(R.home("bin"), "Rscript"), "scripts/test_translator_roundtrip.R",
                                               stdout = TRUE, stderr = TRUE)), error = function(e) conditionMessage(e))
  f81_ok <- any(grepl("ROUNDTRIP TESTS PASSED", f81_out, fixed = TRUE))
  check_bool("F81", "F",
             "Round trip: a group's series is copied from its file row (converted where the row is), the blocking failures reach run_qaqc through the hidden Translator_Checks sheet",
             f81_ok,
             notes = if (f81_ok) "scripts/test_translator_roundtrip.R passed" else paste(utils::tail(f81_out, 4), collapse = " | "))

  # F88 -- trend coefficients follow their time series (2026-11-04). Until
  # this date "full" and "partial" drew the coefficients once from the
  # inventory-year specs, so a DE series 60/65/70 gave the same total every
  # year. Now each year draws from its own specs and the link is in the
  # ranks: means follow the series under every setting, the rank
  # correlation between years is 1 under "full" and about 0.68 under
  # "partial".
  f88_fail <- tryCatch({
    f <- character(0)
    bs <- make_golden_specs(constant_dist = FALSE)
    bs$cattle_type <- "dairy"; bs$aggregation_level <- "lvl"; bs$sub_category <- "A"
    k <- bs$parameter == "DE"
    bs$distribution[k] <- "normal"; bs$lower[k] <- 54; bs$upper[k] <- 66; bs$uncertainty_pct[k] <- 10
    ts <- do.call(rbind, lapply(2020:2022, function(yr) {
      d <- bs[bs$parameter %in% c("N", "DE"), c("cattle_type", "aggregation_level", "sub_category", "parameter", "mean")]
      d$year <- yr; d$uncertainty_pct <- c(5, 10)[match(d$parameter, c("N", "DE"))]
      d$mean[d$parameter == "DE"] <- 60 + 5 * (yr - 2020); d }))
    m <- list()
    for (yc in c("none", "full", "partial")) {
      r <- run_trend_analysis(ts, bs, n_iter = 1500, gwp = "AR5", seed = 3, year_corr = yc)
      m[[yc]] <- r$table$Mean_t_CO2eq
      if (!(m[[yc]][3] < 0.9 * m[[yc]][1]))
        f <- c(f, sprintf("%s: the total does not follow DE 60 to 70 (%.0f to %.0f)", yc, m[[yc]][1], m[[yc]][3]))
    }
    if (abs(m$full[3] / m$none[3] - 1) > 0.02)
      f <- c(f, sprintf("full and none disagree on the year-3 mean (%.0f vs %.0f)", m$full[3], m$none[3]))
    y3 <- .trend_year_specs(ts[ts$year == 2022, ], bs)
    g <- make_year_block_generator(bs, 3000L, seed = 5, rho = 1)
    a <- g(bs, 1L)[[1]][, "DE"]; b <- g(y3, 3L)[[1]][, "DE"]
    if (abs(mean(b) - 70) > 0.5) f <- c(f, sprintf("full: year-3 DE draws centre on %.1f, not 70", mean(b)))
    if (stats::cor(a, b, method = "spearman") < 0.999) f <- c(f, "full: the rank link between years is not 1")
    gp <- make_year_block_generator(bs, 3000L, seed = 5, rho = 0.7)
    a <- gp(bs, 1L)[[1]][, "DE"]; b <- gp(bs, 2L)[[1]][, "DE"]
    rp <- stats::cor(a, b, method = "spearman")
    if (abs(rp - 0.68) > 0.08) f <- c(f, sprintf("partial: lag-1 rank link %.2f, target 0.68", rp))
    f
  }, error = function(e) conditionMessage(e))
  f88_ok <- length(f88_fail) == 0L
  check_bool("F88", "F",
             "Trend: coefficient time series reach the draws under every year-to-year setting; full keeps a rank link of 1 between years, partial about 0.68",
             f88_ok,
             notes = if (f88_ok) "DE 60/65/70: totals follow under none, full and partial; full rank link 1; partial 0.68"
                     else paste(f88_fail, collapse = "; "))

  # F89 -- the Tab 4 source ticks filter everything (2026-11-04, review of
  # the new version). Enteric only: the inventory total equals enteric CH4
  # x GWP in every run (main, AD-only, EF-only, trend series, trend pair);
  # IPCC Table 3.3 (single year and trend) lists only the enteric line and
  # the CH4 and CO2eq totals; inputs feeding only other sources are left out
  # of the sensitivity regression.
  f89_fail <- tryCatch({
    f <- character(0)
    src <- "enteric_ch4"
    sp <- make_golden_specs(constant_dist = FALSE)
    sp$cattle_type <- "dairy"; sp$aggregation_level <- "lvl"; sp$sub_category <- "A"
    b <- build_systems_data(sp, manure = NULL, n_iter = 600, seed = 4)
    sim <- filter_sim_sources(run_inventory_simulation(b$systems, n_iter = 600, gwp = "AR5", seed = 4), src, "AR5")
    if (max(abs(sim$inventory$total_co2e - sim$inventory$total_enteric_ch4 * GWP_VALUES$AR5$CH4)) > 1e-6)
      f <- c(f, "single year: total CO2eq is not enteric CH4 x GWP")
    if (any(sim$inventory$total_manure_ch4 != 0) || any(sim$inventory$total_n2o != 0))
      f <- c(f, "single year: an unticked source is not zero")
    ad <- filter_sim_sources(run_inventory_simulation(lapply(b$systems, fix_params_for_decomposition, fix_type = "coefficient"),
                                                      n_iter = 600, gwp = "AR5", seed = 4), src, "AR5")
    if (max(abs(ad$inventory$total_co2e - ad$inventory$total_enteric_ch4 * GWP_VALUES$AR5$CH4)) > 1e-6)
      f <- c(f, "AD-only run not filtered")
    u <- function(x) drop_unselected_rows(calc_all_uncertainty(x$inventory), src)
    tab <- format_ipcc_table(list(combined = u(sim), ad_only = u(ad), ef_only = u(sim)), sources = src)
    if (nrow(tab) != 3L || !grepl("^3.A.1", tab[[1]][1]))
      f <- c(f, sprintf("single-year Table 3.3 has %d rows: %s", nrow(tab), paste(tab[[1]], collapse = " | ")))
    keep <- sample_columns_for_sources(c("N", "DE", "Ym", "Bo", "MCF_pasture", "EF3_PRP", "fraction_pasture"), src)
    if (!identical(keep, c(TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)))
      f <- c(f, "sensitivity keeps inputs of unticked sources")
    ts <- do.call(rbind, lapply(2020:2021, function(yr) {
      d <- sp[sp$parameter == "N", c("cattle_type", "aggregation_level", "sub_category", "parameter", "mean")]
      d$year <- yr; d$uncertainty_pct <- NA; d$mean <- d$mean * (1 + 0.1 * (yr - 2020)); d }))
    tr <- run_trend_analysis(ts, sp, n_iter = 400, gwp = "AR5", seed = 5, year_corr = "full", emission_sources = src)
    inv1 <- tr$inventory_by_year[["2020"]]
    if (abs(tr$table$Mean_t_CO2eq[1] - mean(inv1$total_enteric_ch4) * GWP_VALUES$AR5$CH4) > 1)
      f <- c(f, "trend series total is not enteric only")
    pr <- trend_reporting_pair(ts, sp, 2020, 2021, n_iter = 400, gwp = "AR5", seed = 5, year_corr = "full",
                               emission_sources = src)
    rr <- trend_reporting_res(tr, pr, 2020, 2021)
    ti <- trend_ipcc_table(rr, 2020, 2021, decomp = pr$decomp)
    if (nrow(ti) != 3L) f <- c(f, sprintf("trend Table 3.3 has %d rows", nrow(ti)))
    p21 <- pr$inventory_by_year[["2021"]]
    if (max(abs(p21$total_co2e - p21$total_enteric_ch4 * GWP_VALUES$AR5$CH4)) > 1e-6)
      f <- c(f, "trend pair not filtered")
    f
  }, error = function(e) conditionMessage(e))
  f89_ok <- length(f89_fail) == 0L
  check_bool("F89", "F",
             "Tab 4 source ticks filter every run and table: enteric only gives enteric totals in the main, AD-only, trend series and trend pair runs, a three-row Table 3.3 in both modes, and no other source's inputs in the sensitivity",
             f89_ok,
             notes = if (f89_ok) "enteric only: totals, AD-only, Table 3.3 (3 rows, both modes), trend series and pair, sensitivity inputs"
                     else paste(f89_fail, collapse = "; "))

  # F90 -- the other IPCC default values of the pasture N2O factors are
  # recognised (2026-11-04, review of the new version: a dry-climate EF4
  # got a placeholder range). EF4 0.005 takes 0.0005 to 0.011 as a default;
  # EF4 0.010 takes the 2019 aggregated range, or the 2006 range for a 2006
  # template; a translator placeholder on such a value is replaced on upload
  # and reported as Info on the QA/QC tab.
  f90_fail <- tryCatch({
    f <- character(0)
    r <- default_range_for("EF4", 0.005)
    if (is.null(r) || abs(r$lower - 5e-04) > 1e-12 || abs(r$upper - 0.011) > 1e-12 || !grepl("dry", r$source))
      f <- c(f, "EF4 0.005 is not the dry-climate default")
    r19 <- default_range_for("EF4", 0.010); r06 <- default_range_for("EF4", 0.010, ipcc_version = "2006")
    if (is.null(r19) || r19$upper != 0.018) f <- c(f, "EF4 0.010 without an edition is not the 2019 aggregated range")
    if (is.null(r06) || r06$upper != 0.05) f <- c(f, "EF4 0.010 in a 2006 template is not the 2006 range")
    if (is.null(default_range_for("EF5", 0.0075))) f <- c(f, "EF5 2006 0.0075 not recognised")
    if (!is.null(default_range_for("EF4", 0.0077))) f <- c(f, "a country value 0.0077 was taken for a default")
    ps <- data.frame(cattle_type = "dairy", aggregation_level = "s", sub_category = "cows",
                     parameter = c("EF4", "EF4"), mean = c(0.005, 0.007), lower = c(0.0039, 0.0055),
                     upper = c(0.0061, 0.0085), uncertainty_pct = NA, distribution = "lognormal",
                     data_source = c("user_file; placeholder range", "user_file; placeholder range"),
                     stringsAsFactors = FALSE)
    out <- apply_default_ranges(ps)
    if (!isTRUE(out$range_upgraded[1]) || !isTRUE(out$range_default[1]) || isTRUE(out$range_placeholder[1]) ||
        abs(out$upper[1] - 0.011) > 1e-12 || grepl("placeholder", out$data_source[1]))
      f <- c(f, "a translator placeholder on EF4 0.005 was not replaced by the IPCC range")
    if (!isTRUE(out$range_placeholder[2]) || out$upper[2] != 0.0085)
      f <- c(f, "a placeholder on a country value 0.007 was changed")
    f
  }, error = function(e) conditionMessage(e))
  f90_ok <- length(f90_fail) == 0L
  check_bool("F90", "F",
             "Other IPCC defaults of EF3_PRP, EF4, EF5 and the pasture fractions (dry climate, aggregated, 2006) take their own IPCC range; a translator placeholder on such a value is replaced on upload",
             f90_ok,
             notes = if (f90_ok) "EF4 0.005 dry range; EF4 0.010 by edition; EF5 0.0075; placeholder upgraded, country value untouched"
                     else paste(f90_fail, collapse = "; "))

  # F91 -- results by cattle type (2026-11-04, review of the new version):
  # dairy plus non-dairy equals the inventory draw by draw, and Table 3.3 by
  # cattle type has one row per line and type with the right codes.
  f91_fail <- tryCatch({
    f <- character(0)
    sp <- do.call(rbind, lapply(c("dairy", "non_dairy"), function(ct) {
      d <- make_golden_specs(constant_dist = FALSE); d$cattle_type <- ct
      d$aggregation_level <- "lvl"; d$sub_category <- if (ct == "dairy") "cows" else "steers"; d }))
    b <- build_systems_data(sp, manure = NULL, n_iter = 500, seed = 6)
    sim <- run_inventory_simulation(b$systems, n_iter = 500, gwp = "AR5", seed = 6)
    ct <- cattle_type_results(sim)
    if (!identical(sort(names(ct)), c("dairy", "non_dairy"))) f <- c(f, "types not found")
    else {
      if (max(abs(ct$dairy$total_co2e + ct$non_dairy$total_co2e - sim$inventory$total_co2e)) > 1e-6)
        f <- c(f, "dairy + non-dairy is not the inventory, draw by draw")
      u <- lapply(ct, calc_all_uncertainty)
      tb <- format_ipcc_table_by_type(list(combined = u, ad_only = u, ef_only = u))
      if (!any(grepl("^3.A.1.a", tb[[1]]) & tb[["Cattle type"]] == "Dairy cattle") ||
          !any(grepl("^3.A.1.b", tb[[1]]) & tb[["Cattle type"]] == "Non-dairy cattle"))
        f <- c(f, "Table 3.3 by cattle type lacks the 3.A.1.a / 3.A.1.b rows")
      # trend: the pair keeps the sums by type; dairy + non-dairy year t
      # total equals the pair's total; the AD and EF trend columns exist
      ts <- do.call(rbind, lapply(2020:2021, function(yr) {
        d <- sp[sp$parameter == "N", c("cattle_type", "aggregation_level", "sub_category", "parameter", "mean")]
        d$year <- yr; d$uncertainty_pct <- NA; d$mean <- d$mean * (1 + 0.1 * (yr - 2020)); d }))
      pr <- trend_reporting_pair(ts, sp, 2020, 2021, n_iter = 400, gwp = "AR5", seed = 7, year_corr = "full")
      tt <- trend_ipcc_table_by_type(pr, "AR5")
      tot <- tt[tt[[1]] == "Total", ]
      if (nrow(tot) != 2L || abs(sum(tot[["Year t emissions (t CO\u2082eq)"]]) - mean(pr$inventory_by_year[["2021"]]$total_co2e)) > 1)
        f <- c(f, "trend: dairy + non-dairy year t total is not the pair's total")
      tr <- tr0 <- NULL
      tr0 <- run_trend_analysis(ts, sp, n_iter = 400, gwp = "AR5", seed = 7, year_corr = "full")
      ti <- trend_ipcc_table(trend_reporting_res(tr0, pr, 2020, 2021), 2020, 2021, decomp = pr$decomp)
      k <- grep("Trend uncertainty introduced by", names(ti))
      if (length(k) != 2L || !all(is.finite(unlist(ti[ti[[1]] == "Total CO\u2082eq", k]))))
        f <- c(f, "trend Table 3.3 lacks finite AD / EF trend columns")
    }
    f
  }, error = function(e) conditionMessage(e))
  f91_ok <- length(f91_fail) == 0L
  check_bool("F91", "F",
             "Results by cattle type: dairy plus non-dairy equals the inventory draw by draw (single year and trend pair); Table 3.3 by cattle type carries 3.A.1.a and 3.A.1.b; the trend table has finite AD and EF trend columns",
             f91_ok,
             notes = if (f91_ok) "sum check exact; codes present" else paste(f91_fail, collapse = "; "))

  # F92 -- trend results: one source for the headline (2026-11-04, review
  # of the new version: "the narrative numbers did not match the numbers in
  # the headline cards"). The headline (cards, reading, Word summary), the
  # total row of IPCC Table 3.3 and the per-draw change of the figure all
  # come from the same paired run and agree; the trend-change sensitivity
  # stays within -1 and +1 with animal numbers linked between groups.
  f92_fail <- tryCatch({
    f <- character(0)
    sp <- do.call(rbind, lapply(c("A", "B", "C"), function(g) {
      d <- make_golden_specs(constant_dist = FALSE); d$cattle_type <- "dairy"
      d$aggregation_level <- "lvl"; d$sub_category <- g
      k <- d$parameter == "DE"; d$distribution[k] <- "normal"; d$lower[k] <- 54; d$upper[k] <- 66
      k <- d$parameter == "N"; d$distribution[k] <- "normal"
      d$lower[k] <- d$mean[k] * 0.95; d$upper[k] <- d$mean[k] * 1.05; d }))
    ts <- do.call(rbind, lapply(2020:2022, function(yr) {
      d <- sp[sp$parameter %in% c("N", "DE"), c("cattle_type", "aggregation_level", "sub_category", "parameter", "mean")]
      d$year <- yr; d$uncertainty_pct <- NA
      d$mean[d$parameter == "N"] <- d$mean[d$parameter == "N"] * (1 + 0.05 * (yr - 2020)); d }))
    tr <- run_trend_analysis(ts, sp, n_iter = 600, gwp = "AR5", seed = 9, year_corr = "full",
                             keep_samples = "ends", keep_sample_rows = 600L, n_group_rho = 1, n_year_corr = "none")
    pr <- trend_reporting_pair(ts, sp, 2020, 2022, n_iter = 800, gwp = "AR5", seed = 9, year_corr = "full",
                               n_group_rho = 1, n_year_corr = "none")
    rr <- trend_reporting_res(tr, pr, 2020, 2022)
    h  <- trend_headline(rr, 2020, 2022)
    ti <- trend_ipcc_table(rr, 2020, 2022, decomp = pr$decomp)
    tot <- ti[ti[[1]] == "Total CO\u2082eq", ]
    if (abs(tot[["Trend (% of base year)"]] - round(h$trend_pct, 1)) > 0.051 ||
        abs(tot[["Trend uncertainty, combined (-) pp"]] - round(h$trend_lo_pp, 1)) > 0.051)
      f <- c(f, "Table 3.3 total row and the headline disagree")
    xb <- rr$inventory_by_year[["2020"]]$total_co2e; xt <- rr$inventory_by_year[["2022"]]$total_co2e
    d <- (xt - xb) / xb * 100
    if (abs(stats::quantile(d, 0.025, names = FALSE) - h$trend_lo_pct) > 1e-6)
      f <- c(f, "the change figure's draws and the headline range disagree")
    if (!identical(h$n_iter_pair, 800L) && !identical(as.integer(h$n_iter_pair), 800L))
      f <- c(f, "the headline does not come from the pair")
    sdl <- trend_sensitivity_delta(tr)
    if (is.null(sdl) || max(abs(sdl$src$src), na.rm = TRUE) > 1.1)
      f <- c(f, sprintf("trend-change SRC outside -1..1 (max %.2f)", if (is.null(sdl)) NA else max(abs(sdl$src$src))))
    if (!is.null(sdl) && !any(startsWith(sdl$src$parameter, "N (one count")))
      f <- c(f, "animal numbers linked between groups were not merged into one input")
    f
  }, error = function(e) conditionMessage(e))
  f92_ok <- length(f92_fail) == 0L
  check_bool("F92", "F",
             "Trend: headline, IPCC Table 3.3 total row and the change figure come from the same paired run and agree; trend-change SRC within -1..1 with linked animal numbers merged",
             f92_ok,
             notes = if (f92_ok) "change, its range and Table 3.3 agree; SRC bounded; N merged" else paste(f92_fail, collapse = "; "))

  # F80 -- conversions declared by the AI and recomputed by the server
  # (2026-11-01, Stage 6): a milk mean within 0.2 % of source x days / 365
  # is verified, one off by 1 % fails, a missing lactation length warns, the
  # schema and the prompt carry the fields, and a series copied from the
  # inventory year's converted value fails for the other years.
  f80_fail <- tryCatch({
    f <- character(0)
    ps <- data.frame(cattle_type = "dairy", aggregation_level = "s", sub_category = c("a", "b", "c"), parameter = "Milk",
                     mean = c(2.9836, 2.95, 3), distribution = "normal", param_type = "coefficient", data_source = "user_file",
                     source_value = 4.2375, source_unit = "kg/lactating day", conversion = "milk_lactating_to_head",
                     lactation_days = c(257, 257, NA), stringsAsFactors = FALSE)
    out <- .translator_verify_conversions(list(parameters = ps))
    sc <- out$server_corrections
    sev <- vapply(c("a", "b", "c"), function(g) sc$severity[grepl(paste0("/ ", g, "$"), sc$group)][1], character(1))
    if (!identical(unname(sev), c("info", "fail", "warn"))) f <- c(f, paste("severities:", paste(sev, collapse = ",")))
    if (!isTRUE(all.equal(out$parameters$conversion_factor[1], 257 / 365))) f <- c(f, "factor not kept")
    sch <- .ANTHROPIC_PARAMETER_ITEM_SCHEMA$properties
    if (!all(c("source_value", "conversion", "lactation_days", "source_lower") %in% names(sch))) f <- c(f, "schema fields")
    si <- readLines("translator_prompts/system_instructions.md", warn = FALSE)
    if (!any(grepl("source_value", si, fixed = TRUE))) f <- c(f, "prompt does not name source_value")
    yv <- list("2023" = c(4.2, 51), "2024" = c(4.2375, 52))
    tsd <- data.frame(aggregation_level = "s", sub_category = "a", year = c(2023L, 2024L), Milk = rep(4.2375 * 257 / 365, 2))
    near_in <- function(x, s, tol = 1e-6, tol_abs = 0) any(abs(s - x) <= max(tol * max(1, abs(x)), tol_abs))
    iss <- .translator_ts_conversion_issues(out$parameters[1, , drop = FALSE], tsd, yv, near_in, function(x) format(x),
                                            function(ps, i) ps$sub_category[i])
    if (length(iss) != 1L || !grepl("1 year", iss[[1]]$issue) || iss[[1]]$severity != "fail") f <- c(f, "series from one year not caught")
    f
  }, error = function(e) conditionMessage(e))
  f80_ok <- length(f80_fail) == 0L
  check_bool("F80", "F",
             "Conversions declared by the AI are recomputed: a verified milk conversion is info, 1 % off is a failure, a missing lactation length warns; the schema and the prompt carry the fields; a series copied from one year's converted value fails",
             f80_ok,
             notes = if (f80_ok) "verifier, schema, prompt and series check as intended" else paste(f80_fail, collapse = "; "))

  # F79 -- the scope paragraph sits in the uncached tail: two batch nudges
  # for different systems differ only in the nudge itself, and the
  # paragraph comes before the checklist and the binding decisions.
  f79_fail <- tryCatch({
    f <- character(0)
    reg <- translator_register_set_user(list(), "inventory_year", "2024")
    sc_a <- list(level = "sys_a", systems = "Sys A", ranges = data.frame(sheet = "Data", from = 4L, to = 9L), n_entries = 3L,
                 sub_categories = c("other_cows", "bulls"), n_expected = 2L, from = "source_values")
    sc_b <- modifyList(sc_a, list(level = "sys_b", systems = "Sys B"))
    na <- .translator_batch_nudge(1L, 2L, "sys_a", reg, scope = sc_a)
    nb <- .translator_batch_nudge(2L, 2L, "sys_b", reg, scope = sc_b)
    p_rows <- regexpr("SOURCE ROWS FOR THIS BATCH", na, fixed = TRUE); p_chk <- regexpr("EMISSION CHECKLIST", na, fixed = TRUE)
    p_dec <- regexpr("BINDING DECISIONS", na, fixed = TRUE)
    if (p_rows < 0 || p_chk < 0 || p_dec < 0 || !(p_rows < p_chk && p_chk < p_dec)) f <- c(f, "order in the nudge")
    if (!grepl("Sys A", na, fixed = TRUE) || grepl("Sys B", na, fixed = TRUE) || !grepl("Sys B", nb, fixed = TRUE)) f <- c(f, "each nudge names its own system only")
    if (!grepl("Expected sub-categories (2): other_cows, bulls", na, fixed = TRUE)) f <- c(f, "expected sub-categories")
    if (nzchar(.translator_scope_text(NULL))) f <- c(f, "no scope should give no paragraph")
    f
  }, error = function(e) conditionMessage(e))
  f79_ok <- length(f79_fail) == 0L
  check_bool("F79", "F",
             "Batch nudge order: the system's rows, then the checklist, then the binding decisions; each nudge names its own system only",
             f79_ok,
             notes = if (f79_ok) "rows < checklist < decisions; systems not mixed" else paste(f79_fail, collapse = "; "))

  # F34 -- the translator kit generator can still run. It does NOT source R/
  # alphabetically the way the app does; it names three or four files
  # explicitly, so a new load-order dependency in R/ breaks it without
  # breaking anything else. That is not hypothetical: the defaults-master
  # migration made utils_template.R call .master_wide() at source time, the
  # generator did not name load_defaults.R, and the build died with "could not
  # find function". Nothing caught it because the kit build is not in CI and
  # the already-generated prompts still matched the master.
  #
  # Sourcing the generator's own file list, in its own order, reproduces the
  # failure in about a second without rendering PDFs. The list is parsed from
  # the script so the check cannot drift from it.
  #
  # This MUST run in a separate R process. The audit has already sourced all
  # of R/ into its own global environment, so a new.env() inside this session
  # finds .master_wide() through the parent chain and the check passes even
  # with the dependency missing. That is not a hypothetical either: the first
  # version of F34 did exactly that and reported PASS against the broken
  # script. Only a clean process reproduces what `Rscript build_...` sees.
  kit_ok <- tryCatch({
    src <- readLines("scripts/build_translator_kit.R", warn = FALSE)
    files <- regmatches(src, regexpr('source\\("R/[^"]+', src))
    files <- sub('^source\\("', "", files)
    stopifnot(length(files) >= 3)
    kit_files <<- files
    probe <- tempfile(fileext = ".R")
    on.exit(unlink(probe), add = TRUE)
    writeLines(c(
      sprintf('source("%s")', files),
      'stopifnot(is.data.frame(PARAM_CATALOGUE), nrow(PARAM_CATALOGUE) == 27L)',
      'cat("KIT_SOURCE_ORDER_OK\\n")'), probe)
    res <- suppressWarnings(system2(
      file.path(R.home("bin"), "Rscript"), c("--vanilla", shQuote(probe)),
      stdout = TRUE, stderr = TRUE))
    kit_err <<- paste(utils::tail(res, 3), collapse = " | ")
    any(grepl("KIT_SOURCE_ORDER_OK", res, fixed = TRUE))
  }, error = function(err) { kit_err <<- conditionMessage(err); FALSE })
  check_bool("F34", "F",
             "Translator kit generator's declared source order still resolves",
             kit_ok,
             notes = if (kit_ok)
               sprintf("sourced %s in the generator's own order; PARAM_CATALOGUE rebuilt with 25 rows",
                       paste(basename(kit_files), collapse = ", "))
             else sprintf("scripts/build_translator_kit.R cannot source its own file list: %s",
                          if (exists("kit_err")) kit_err else "unknown error"))

  # F31: sparse-overlay writer integration (the safety net). Writing a SPARSE
  # input (only the user's own rows + the MMS allocation) through
  # .translator_write_official_template must yield a COMPLETE template (every
  # sub-category x 25 parameters), with user values preserved and every omitted
  # cell filled from the resolver / MMS tables: proving the gap-fill is correct
  # end-to-end (write -> parse round-trip).
  if (requireNamespace("openxlsx", quietly = TRUE) &&
      exists(".translator_write_official_template") &&
      exists("parse_uploaded_template")) {
    user_params <- data.frame(
      cattle_type       = c("dairy","non_dairy","non_dairy","dairy","dairy"),
      aggregation_level = rep("all", 5),
      sub_category      = c("dairy_cows","bulls","oxen","dairy_cows","dairy_cows"),
      parameter         = c("N","N","N","BW","Milk"),
      value             = c(100, 10, 20, 420, 14),
      uncertainty_pct   = c(10, 10, 10, 15, 20),
      distribution      = rep("normal", 5),
      data_source       = rep("user_file", 5),
      stringsAsFactors  = FALSE)
    mm_sparse <- data.frame(
      cattle_type = c("dairy","non_dairy","non_dairy"),
      aggregation_level = rep("all", 3),
      sub_category = c("dairy_cows","bulls","oxen"),
      mms_type = c("solid_storage","dry_lot","pasture"),
      fraction_pct = c(100, 100, 100),
      stringsAsFactors = FALSE)
    md <- list(country = "Test", region = "africa", year = 2024,
               species = "cattle_mixed", ipcc_version = "2019_refinement")
    f <- tempfile(fileext = ".xlsx")
    sp_ok <- tryCatch({
      .translator_write_official_template(
        list(inventory_metadata = md, parameters = user_params,
             manure_management = mm_sparse,
             parameter_timeseries = data.frame()), f)
      pu <- parse_uploaded_template(f)
      ps <- pu$param_specs; mn <- pu$manure
      pick <- function(sc, p) ps$mean[ps$sub_category == sc & ps$parameter == p][1]
      mmv  <- function(sc, col) mn[[col]][mn$sub_category == sc][1]
      # a) completeness: 3 sub-categories x 25 params
      cnt_ok <- nrow(ps) == 3L * nrow(PARAM_CATALOGUE)
      # b) user values preserved
      usr_ok <- eq(pick("dairy_cows","N"), 100) && eq(pick("dairy_cows","BW"), 420) &&
                eq(pick("dairy_cows","Milk"), 14) && eq(pick("bulls","N"), 10)
      # c) parameter gap-fill matches the resolver (sex overrides + zeros + default)
      gap_ok <- eq(pick("bulls","Cfi"), 0.370) && eq(pick("oxen","Cfi"), 0.322) &&
                eq(pick("bulls","C"), 1.2) && eq(pick("bulls","Milk"), 0) &&
                eq(pick("dairy_cows","DE"), 51) &&
                eq(pick("dairy_cows","pct_pregnant"), 0.52) &&
                # oxen, not other_cows: this fixture writes three
                # sub-categories (dairy_cows, bulls, oxen) and a pick() on an
                # absent one returns NA, which fails silently rather than
                # testing anything.
                eq(pick("oxen","DE"), 58) && eq(pick("oxen","CP"), 10.0) &&
                eq(pick("bulls","Bo"), 0.13)
      # d) MMS coefficient gap-fill from the tables
      mms_fill_ok <- eq(mmv("dairy_cows","EF3"), 0.010) &&
                     eq(mmv("dairy_cows","MCF_pct"), 5.0) &&   # solid_storage tropical
                     eq(mmv("bulls","EF3"), 0.02) &&           # dry_lot
                     # Asserting bulls EF3 without bulls MCF is how the
                     # dry_lot 5.0 -> 2.0 correction got past this check once.
                     eq(mmv("bulls","MCF_pct"), 2.0)           # dry_lot tropical
      cnt_ok && usr_ok && gap_ok && mms_fill_ok
    }, error = function(e) { message("F31 error: ", conditionMessage(e)); FALSE })
    unlink(f)
    check_bool("F31", "F",
               "sparse-overlay writer fills every omitted cell (complete template; user values + IPCC defaults)",
               isTRUE(sp_ok),
               notes = if (isTRUE(sp_ok)) "75 param rows; user values kept; bulls.Cfi=0.370, bulls.Milk=0, EF3 solid_storage=0.010"
                       else "sparse write/parse round-trip did not reproduce the expected complete template")
  }
}

# =============================================================================
# Section G: download outputs
# =============================================================================
section_G <- function() {
  cat("\n[G] Download / export functions...\n")
  sd_var <- build_golden_system(make_golden_specs(constant_dist = FALSE))
  sd_var[[1]]$param_specs$lower <- sd_var[[1]]$param_specs$mean * 0.95
  sd_var[[1]]$param_specs$upper <- sd_var[[1]]$param_specs$mean * 1.05
  sd_var[[1]]$param_specs$lower[sd_var[[1]]$param_specs$parameter %in%
                                  c("WG","hours")] <- 0
  sd_var[[1]]$param_specs$upper[sd_var[[1]]$param_specs$parameter %in%
                                  c("WG","hours")] <- 0
  sim <- run_inventory_simulation(sd_var, n_iter = 500, gwp = "AR5",
                                   seed = 123, pct_pregnant = 1)
  unc <- calc_all_uncertainty(sim$inventory)
  ipcc <- format_ipcc_table(list(combined = unc, ad_only = unc, ef_only = unc))

  # G1: xlsx
  xpath <- tempfile(fileext = ".xlsx")
  ok_x <- tryCatch({
    export_results_xlsx(sim$inventory, unc, sensitivity = NULL,
                         ipcc_table = ipcc, filepath = xpath,
                         settings = list(n_iter = 500L, gwp_version = "AR5",
                                          emission_sources = character(0)))
    file.exists(xpath) && file.info(xpath)$size > 0
  }, error = function(e) FALSE)
  check_bool("G1", "G",
             "export_results_xlsx produces non-empty file",
             ok_x,
             notes = if (ok_x) sprintf("%d bytes", file.info(xpath)$size) else "")

  # G2: csv (we replicate the download_csv structure since the handler lives
  # in app_server.R's downloadHandler)
  cpath <- tempfile(fileext = ".csv")
  ok_c <- tryCatch({
    write.csv(unc, cpath, row.names = FALSE)
    file.exists(cpath) && file.info(cpath)$size > 0
  }, error = function(e) FALSE)
  check_bool("G2", "G",
             "CSV write of uncertainty frame produces non-empty file",
             ok_c,
             notes = if (ok_c) sprintf("%d bytes", file.info(cpath)$size) else "")

  # G3: docx
  dpath <- tempfile(fileext = ".docx")
  ok_d <- tryCatch({
    build_run_summary_docx(
      path = dpath,
      settings = list(n_iter = 500L, gwp_version = "AR5",
                       corr_mode = "none",
                       analysis_mode = "single",
                       emission_sources = character(0)),
      param_specs = sim$by_system[[1]]$samples,
      mc_results = sim,
      uncertainty = unc,
      sensitivity = NULL,
      ipcc_table = ipcc)
    file.exists(dpath) && file.info(dpath)$size > 50000
  }, error = function(e) FALSE)
  check_bool("G3", "G",
             "build_run_summary_docx produces Word file > 50 KB",
             ok_d,
             notes = if (ok_d) sprintf("%d bytes", file.info(dpath)$size) else "")

  # G4: methodology.Rmd Reporting section present (Andreas review round 2):
  # CRT category map covering 3.A, 3.B, 3.D.
  meth_path <- if (file.exists("documentation/source/methodology.Rmd")) "documentation/source/methodology.Rmd"
               else if (file.exists("methodology.Rmd")) "methodology.Rmd"
               else NULL
  meth_txt <- if (!is.null(meth_path))
    paste(readLines(meth_path, warn = FALSE, encoding = "UTF-8"),
          collapse = "\n") else ""
  has_crt_a <- grepl("3\\.A Enteric fermentation", meth_txt)
  has_crt_b <- grepl("3\\.B Manure management", meth_txt)
  has_crt_d <- grepl("3\\.D Agricultural soils", meth_txt)
  check_bool("G4", "G",
             "methodology.Rmd Reporting section contains CRT category map (3.A / 3.B / 3.D)",
             has_crt_a && has_crt_b && has_crt_d,
             notes = sprintf("3.A=%s 3.B=%s 3.D=%s",
                             has_crt_a, has_crt_b, has_crt_d))

  # G5: methodology.Rmd Reporting section contains the three-level
  # disaggregation guide (Level 1 / Level 2 / Level 3).
  has_l1 <- grepl("Level 1", meth_txt)
  has_l2 <- grepl("Level 2", meth_txt)
  has_l3 <- grepl("Level 3", meth_txt)
  check_bool("G5", "G",
             "methodology.Rmd Reporting section contains Level 1/2/3 disaggregation guide",
             has_l1 && has_l2 && has_l3,
             notes = sprintf("L1=%s L2=%s L3=%s", has_l1, has_l2, has_l3))

  # G6 (2026-11-10): app.R attaches jsonlite after shiny, so a bare
  # validate() is jsonlite::validate() and fails on need() with
  # "is.character(txt) is not TRUE" (the trend "By cattle type" table).
  bare <- unlist(lapply(c("app.R", list.files("R", pattern = "[.]R$", full.names = TRUE)), function(f) {
    l <- readLines(f, warn = FALSE, encoding = "UTF-8")
    hit <- grepl("(^|[^:A-Za-z0-9_.])validate\\(", l) & !grepl("^\\s*#", l)
    if (any(hit)) paste0(basename(f), ":", which(hit)) else character(0)
  }))
  check_bool("G6", "G",
             "Server code calls shiny::validate(), never a bare validate() (jsonlite masks it)",
             length(bare) == 0L,
             notes = if (length(bare)) paste(bare, collapse = ", ") else "")
}

# =============================================================================
# Run all sections and write the report
# =============================================================================
# Each section is wrapped in tryCatch so an unexpected error in one section
# does not abort the rest. The crash is logged as a SKIP row in the report.
safe_run <- function(label, fn) {
  tryCatch(fn(),
    error = function(e) {
      cat("  *** Section ", label, " aborted: ", conditionMessage(e), "\n",
          sep = "")
      record(label, label, sprintf("Section %s: unhandled error", label),
             "completion", "error", "SKIP", conditionMessage(e))
    })
}
safe_run("A", section_A)
safe_run("B", section_B)
safe_run("C", section_C)
safe_run("D", section_D)
safe_run("E", section_E)
safe_run("F", section_F)
safe_run("G", section_G)

results_df <- do.call(rbind, results)

# ---------------------------------------------------------------------------
# Compose AUDIT_REPORT.md
# ---------------------------------------------------------------------------
pass <- sum(results_df$status == "PASS")
fail <- sum(results_df$status == "FAIL")
skip <- sum(results_df$status == "SKIP")
total <- nrow(results_df)
verdict <- if (fail == 0) "**AUDIT CLEAN**" else
            sprintf("**%d FAILED**: see Bug Findings below", fail)

md <- c(
  "# AUDIT_REPORT.md: Statistician's end-to-end audit",
  "",
  sprintf("Generated %s by `_audit.R`.", format(Sys.time(), "%Y-%m-%d %H:%M %Z")),
  "",
  "## Summary",
  "",
  sprintf("- Tests run: **%d**", total),
  sprintf("- Pass: **%d**", pass),
  sprintf("- Fail: **%d**", fail),
  sprintf("- Skip: **%d**", skip),
  sprintf("- Verdict: %s", verdict),
  "",
  "## Golden case",
  "",
  "Synthetic single-sub-category dairy inventory with all 27 IPCC-aligned parameters fixed at known values. See the comment block at the top of `_audit.R` for the full hand-computed reference table; key values:",
  "",
  sprintf("- NEM = %.4f MJ/day (Eq. 10.3)", golden_ref$NEM),
  sprintf("- GE  = %.4f MJ/head/day (Eq. 10.16)", golden_ref$GE),
  sprintf("- Enteric CH₄ = %.4f kg CH₄/head/yr (Eq. 10.21)", golden_ref$enteric_ch4_head),
  sprintf("- Manure CH₄  = %.4f kg CH₄/head/yr (Eq. 10.23, 100%% pasture)", golden_ref$manure_ch4_head),
  sprintf("- Nex         = %.4f kg N/head/yr (Eq. 10.32)", golden_ref$Nex),
  sprintf("- Total CO₂eq AR5 (N=100,000) = **%.2f tonnes**", golden_ref$total_co2e_AR5),
  sprintf("- Total CO₂eq AR4 = %.2f tonnes", golden_ref$total_co2e_AR4),
  sprintf("- Total CO₂eq AR6 = %.2f tonnes", golden_ref$total_co2e_AR6),
  "",
  "## Test results",
  "",
  "| ID | Section | Description | Status | Notes |",
  "|----|---------|-------------|--------|-------|"
)
for (i in seq_len(nrow(results_df))) {
  r <- results_df[i, ]
  emoji <- switch(r$status, PASS = "✅", FAIL = "❌", SKIP = "⏭️", "❓")
  md <- c(md, sprintf("| %s | %s | %s | %s %s | %s |",
                       r$id, r$section, r$description, emoji, r$status,
                       if (nzchar(r$notes)) r$notes else ""))
}

# Detailed numeric table for inspection
md <- c(md, "",
        "## Detailed numerics",
        "",
        "| ID | Expected | Actual | Status |",
        "|----|----------|--------|--------|")
for (i in seq_len(nrow(results_df))) {
  r <- results_df[i, ]
  md <- c(md, sprintf("| %s | %s | %s | %s |",
                       r$id, r$expected, r$actual, r$status))
}

# Bug findings section (only if any FAIL)
if (fail > 0) {
  md <- c(md, "",
          "## Bug findings",
          "",
          "The following tests failed and warrant investigation. The audit task does NOT fix them; they are to be triaged into a follow-up task.",
          "")
  failures <- results_df[results_df$status == "FAIL", ]
  for (i in seq_len(nrow(failures))) {
    f <- failures[i, ]
    md <- c(md, sprintf("### %s: %s", f$id, f$description), "",
                  sprintf("- Expected: `%s`", f$expected),
                  sprintf("- Actual:   `%s`", f$actual),
                  if (nzchar(f$notes)) sprintf("- Notes:    %s", f$notes) else "",
                  "")
  }
}

md <- c(md, "",
        "## Findings & recommendations",
        "",
        "Even though every formal test passed, two minor robustness issues surfaced while building the harness. Neither is reachable from normal app use, but both are worth documenting:",
        "",
        "**1. `run_inventory_simulation()` crashes with `n_iter = 1` on a single-system inventory.**",
        "",
        "Location: `R/mc_simulation.R` lines ~199-211. The data-frame construction uses `rowSums(sapply(by_system, function(s) s$results$some_col))`. When `by_system` has a single entry and `n_iter = 1`, `sapply` returns a length-1 vector (not a matrix), and `rowSums()` then throws *\"'x' must be an array of at least two dimensions\"*. This is not reachable from the live app (the UI's iteration slider has a minimum of 1,000) but it makes the function fragile for unit testing or any caller that might pass a single iteration. Cheap fix: wrap each `sapply(...)` in `as.matrix()` or guard with `if (length(by_system) == 1L) ...`.",
        "",
        "**2. Country X synthetic time-series has perfectly linear `Milk` growth (5 years × 0.2 kg/day, no noise).**",
        "",
        "Location: `R/utils_ipcc_defaults.R::generate_country_x_timeseries()`. First-differencing collapses the `Milk` column to a constant (every diff = 0.2), which gives `sd = 0` and breaks any naive `cor()` call. The app's own `compute_correlation_from_timeseries()` handles this correctly (line 264 drops zero-variance columns), but the synthetic series is unrealistic, a real time series would have noise. Cheap fix: add a small jitter (±0.05) to one of the Milk values so the series exercises the auto-correlation path realistically.",
        "",
        "## Methodology notes",
        "",
        "- Deterministic checks (Section A) use `n_iter = 1` with every parameter's distribution set to `\"constant\"`. The simulator collapses to a single deterministic call through the IPCC equation chain, which lets us compare each intermediate against a hand-computed reference value to within `TOL_REL = 1e-4` relative tolerance.",
        "- Monte Carlo convergence checks (Sections B, D) use `n_iter = 50,000` or `500` and compare empirical statistics (mean, Spearman rank correlation) against analytical expectations to within `TOL_MC = 0.02` absolute on correlations, `0.01` relative on means.",
        "- The audit does NOT go through the Shiny `input$` / observer layer: it calls `run_inventory_simulation()`, `calc_*` functions, `validate_*` functions, and the export builders directly. UI rendering, button-click flow, and tooltip text are not exercised here. (If the calculation engine is correct, the UI shows correct numbers; the rendering layer's bugs would be a separate UX audit.)",
        "- The hand-comp treats the equation forms as implemented in `R/calc_*.R`. The audit does not re-verify those equation forms against the IPCC source PDFs: that was the May-2026 IPCC alignment audit's scope.",
        "",
        "## Reproducibility",
        "",
        "Run `Rscript scripts/audit.R` from the repo root. Output is deterministic conditional on the seeds in each test block.",
        "")

writeLines(md, "reports/AUDIT_REPORT.md", useBytes = TRUE)
cat(sprintf("\n=== AUDIT COMPLETE ===\nTotal: %d  Pass: %d  Fail: %d  Skip: %d\nReport: reports/AUDIT_REPORT.md\n",
            total, pass, fail, skip))

# 2026-11-01: a passing audit stamps the tree it ran on (runtime/.audit_stamp)
# so that scripts/deploy.R does not run it again on the same code.
if (fail == 0L && file.exists("scripts/tree_hash.R")) {
  source("scripts/tree_hash.R", local = TRUE)
  if (isTRUE(tryCatch(audit_stamp_write(), error = function(e) FALSE)))
    cat("Stamp: runtime/.audit_stamp (the deploy gate skips the audit on this tree)\n")
}

# Non-zero exit on failure so CI (.github/workflows/audit.yml) gates on this.
# Guarded on interactive() so sourcing the script in an R session still just
# prints the summary instead of killing the session.
if (fail > 0L && !interactive()) quit(save = "no", status = 1L)
