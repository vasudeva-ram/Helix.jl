# Fast inspection of the quotient transition reduction on the real parsed models,
# skipping the expensive EGM compile (skip_compilation=true). Prints the outer
# (genuine) set, cut size, residual blocks, recursions, and sequential steps.
#   JULIA_LOAD_PATH="@:@stdlib" julia --project --startup-file=no test/inspect_quotient_reduction.jl

using Helix

const MODELS = [
    ("Krusell–Smith", "test/models/krusell_smith/KrusellSmith_compiled.yaml"),
    ("NK RANK",       "test/models/nk_rank/NK_RANK.yaml"),
    ("One-asset HANK","test/models/one-asset-hank/OneAsset_compiled.yaml"),
    ("Two-asset HANK","test/models/two-asset-hank/TwoAsset_compiled.yaml"),
]

for (name, yaml) in MODELS
    path = joinpath(@__DIR__, "..", yaml)
    isfile(path) || (println("\n===== $name =====  (YAML not found: $yaml)"); continue)
    local spec, rep
    try
        spec = Helix.build_model_from_yaml(path; skip_compilation = true)
        rep  = Helix.quotient_reduction_report(spec)
    catch err
        println("\n===== $name =====  ERROR: ", err)
        continue
    end
    endog = collect(Symbol, Helix.vars_of_type(spec, :endogenous))
    println("\n===== $name =====")
    println("  endogenous: $(length(endog))   hh_inputs: ", spec.hh_agg_inputs)
    println("  cut/flow (GE loops): ", rep.cut_flow)
    println("  OUTER (genuine) [$(length(rep.outer))]: ", rep.outer)
    println("  targets [$(length(rep.targets))]: ", rep.targets)
    if !isempty(rep.blocks)
        println("  residual blocks (kept genuine in Stage B → SolvedBlocks in C):")
        for (bt, mem) in rep.blocks
            println("    ", bt, " (k=", length(mem), "): ", mem)
        end
    end
    if !isempty(rep.recursions)
        bwd = [v for (v, t) in rep.recursions if t == Helix.QR_BACKWARD]
        fwd = [v for (v, t) in rep.recursions if t == Helix.QR_FORWARD]
        isempty(bwd) || println("  backward recursions: ", bwd)
        isempty(fwd) || println("  forward recursions:  ", fwd)
    end
    println("  sequential steps: $(length(rep.seq))")
end

println()
