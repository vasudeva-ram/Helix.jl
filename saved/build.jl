# build.jl — Helix's collection of saved steady states, which `use: saved`
# reads (Docs/site_modes_and_saved_results.md §2.4; the lookup is
# `_load_saved_ss` in src/Results.jl).
#
# Solves the steady states of every tutorial and calibration variant and saves
# each as `<model file name>.helixss` in this folder. Then checks the
# collection: each model file, with `use: saved` in place of its steady-state
# searches, must find its own saved steady state and pass the verification.
#
# Rebuild after any change to Helix's numerics or to a tutorial's model. From
# the repo root:
#   julia --project --threads=4 saved/build.jl              # all of them
#   julia --project --threads=4 saved/build.jl <model.yaml>  # one
#   julia --project --threads=4 saved/build.jl --check       # check only

using Helix
using YAML

const ROOT  = normpath(joinpath(@__DIR__, ".."))
# The collection is written into this folder (or HELIX_SAVED_DIR), never into
# the release's artifact, which Helix.saved_steady_states_dir() would name in a
# checkout whose saved/ is still empty once Artifacts.toml lists one (found by
# the install workflow, 2026-12-11).
const OUT   = get(ENV, "HELIX_SAVED_DIR", @__DIR__)
const MODELS = [
    "tutorials/rbc/RBC-Tutorial.yaml",
    "tutorials/krusell_smith/KrusellSmith-Tutorial.yaml",
    "tutorials/krusell_smith/KrusellSmith-Tutorial-Calibration.yaml",
    "tutorials/nk/NK-Tutorial.yaml",
    "tutorials/nk/NK-Tutorial-Calibration.yaml",
    "tutorials/nk2/NK2-Tutorial.yaml",
    "tutorials/tank/TANK-Tutorial.yaml",
    "tutorials/olg/OLG-Tutorial.yaml",
    "tutorials/one-asset-hank/OneAssetHANK-Tutorial.yaml",
    "tutorials/one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml",
    "tutorials/two-beta/TwoBeta-Tutorial.yaml",
    "tutorials/labor-search-hank/LaborSearch-Tutorial.yaml",
    "tutorials/two-asset-hank/TwoAssetHANK-Tutorial.yaml",
    "tutorials/two-asset-hank/TwoAssetHANK-Tutorial-Calibration.yaml",
]

entry_name(file) = splitext(basename(file))[1]

"Solve `file`'s steady states and save them to the collection."
function save_one(file)
    spec = build_model(joinpath(ROOT, file))
    res  = get_steady_state(spec)
    res.diagnostics.initial.converged && res.diagnostics.ending.converged ||
        error("$file: the steady state did not converge; nothing saved")
    save_steady_state(res, joinpath(OUT, entry_name(file)))
end

"""
`file` with each of its steady-state blocks replaced by `use: saved`, written
beside it (relative paths in the file still resolve); returns the copy's path.
"""
function saved_copy(file)
    path = joinpath(ROOT, file)
    doc  = YAML.load_file(path; dicttype = Dict{String, Any})
    host = haskey(doc, "steady_states") ? doc :
           get(doc, "calibration", Dict{String, Any}())
    ss   = get(host, "steady_states", nothing)
    ss isa AbstractDict || error("$file: no steady_states block")
    for label in ("initial", "ending")
        haskey(ss, label) && (ss[label] = Dict{String, Any}("use" => "saved"))
    end
    copy_path = joinpath(dirname(path), "." * entry_name(file) * "-use-saved.yaml")
    YAML.write_file(copy_path, doc)
    return copy_path
end

"Does `file`, with `use: saved`, choose its own entry, and does that verify?"
function check_one(file)
    copy_path = saved_copy(file)
    # The copy's solve log goes to a temporary folder, not beside the tutorial.
    withenv("HELIX_LOG_DIR" => mktempdir()) do
        _check_copy(file, copy_path)
    end
end

function _check_copy(file, copy_path)
    try
        spec   = build_model(copy_path)
        chosen = Helix._load_saved_ss(spec, :initial).saved
        chosen == entry_name(file) ||
            error("$file: `use: saved` chose `$chosen`, not its own entry")
        res = get_steady_state(spec)
        res.diagnostics.initial.converged && res.diagnostics.ending.converged ||
            error("$file: `use: saved` did not verify")
    finally
        rm(copy_path; force = true)
    end
end

function main(args)
    check_only = "--check" in args
    files = filter(a -> a != "--check", args)
    isempty(files) && (files = MODELS)
    mkpath(OUT)
    failed = Dict{String, String}()
    if !check_only
        for f in files
            println("\n━━ saving ", f)
            try
                save_one(f)
            catch err
                failed[f] = "save: " * sprint(showerror, err)
            end
        end
    end
    for f in files
        haskey(failed, f) && continue
        println("\n━━ checking ", f)
        try
            check_one(f)
        catch err
            failed[f] = "check: " * sprint(showerror, err)
        end
    end
    println("\n━━ ", length(files) - length(failed), " of ", length(files), " passed")
    for (f, m) in failed
        println("  ✗ ", f, "\n    ", first(m, 600))
    end
    isempty(failed) || exit(1)
end

main(ARGS)
