# The model of test/composable_olg_search.jl and bench/composable_olg_search_pert_pf.jl:
# test/models/olg/OLG_3period.yaml with an employment state Ω whose job-finding rate
# f = f0·w^ξf is an aggregate variable, separation rate s_sep = 0.1, T = 60.
# `named`: all newborns unemployed (`Ω: [1.0, 0.0]` under `entry: distribution:`);
# otherwise Ω is left out and newborns draw its stationary distribution at the
# steady state. `ending`: a second steady state with Z = 1.05.

const _CS_OLG3 = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")

function _cs_variant(; named::Bool = false, ending::Bool = false)
    s = read(_CS_OLG3, String)
    edit(a, b) = (n = count(a, s); n == 1 || error("composable_olg_search: anchor found $n times: $(repr(a))");
                  s = replace(s, a => b))
    edit("  parameters:\n", "  parameters:\n" *
         "    - param: \"f0\"\n      description: \"job-finding scale\"\n      value: 0.6\n" *
         "    - param: \"ξf\"\n      description: \"job-finding elasticity to the wage\"\n      value: 0.5\n" *
         "    - param: \"s_sep\"\n      description: \"separation rate\"\n      value: 0.1\n")
    # The job-finding rate is a definition of the firm (the file's one `definitions:`).
    edit("    definitions:\n", "    definitions:\n      - description: \"Job-finding rate\"\n" *
         "        defined_var: \"f\"\n        expression: \"f = f0 * w^ξf\"\n")
    tm = "        transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"\n"
    edit(tm, tm *
         "      - state: \"Ω\"\n        description: \"Employment (0 = unemployed)\"\n" *
         "        type: \"exogenous\"\n" *
         "        grid: \"[0, 1]\"\n" *
         "        transition: \"[1-f f; s_sep 1-s_sep]\"\n")
    named && edit("        j: [1.0, 0.0, 0.0]          # all newborns enter at age 1\n",
                  "        j: [1.0, 0.0, 0.0]          # all newborns enter at age 1\n        Ω: [1.0, 0.0]\n")
    edit("(1 - τ_w)*(w*e*n)", "(1 - τ_w)*(w*e*Ω*n)")
    edit("λ * (1 - τ_w) * w * e = η", "λ * (1 - τ_w) * w * e * Ω = η")
    edit("N = Σ(e * n)", "N = Σ(e * Ω * n)")
    guesses = "        r: 0.85, (0.0, 2.0)\n        w: 0.39, (0.0, Inf)\n        Y: 0.53, (0.0, Inf)\n" *
              "        L: 0.6, (0.0, Inf)\n        N: 0.6, (0.0, Inf)\n        K: 0.18, (0.0, Inf)\n" *
              "        Tax: 0.054, (0.0, Inf)\n        f: 0.37, (0.0, 1.0)\n"
    edit("        L: 0.91, (0.0, Inf)\n        N: 0.91, (0.0, Inf)\n",
         "        L: 0.6, (0.0, Inf)\n        N: 0.6, (0.0, Inf)\n        f: 0.37, (0.0, 1.0)\n")
    ending && edit("        Tax: 0.054, (0.0, Inf)\n",
                   "        Tax: 0.054, (0.0, Inf)\n    ending:\n      fixed:\n        Z: 1.05\n      guesses:\n" *
                   guesses)
    # The path of Z ends at its value in the ending steady state (checked at the
    # parse since 2026-12-02).
    ending && edit("ar1_path(z_0 = 1.0,", "ar1_path(z_0 = 1.05,")
    edit("      value: 150\n", "      value: 60\n")
    path = joinpath(mktempdir(), "olg_search.yaml")
    write(path, s)
    return path
end

