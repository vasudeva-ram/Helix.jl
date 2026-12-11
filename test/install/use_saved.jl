# use_saved.jl — tutorials solved with `use: saved`, from saved steady states
# that another machine built (Docs/chunk5_design.md §5.5).
#
#   HELIX_SAVED_DIR=<folder of .helixss files> \
#     julia --project=<environment> --threads=4 test/install/use_saved.jl
#
# For each .helixss file in the folder whose tutorial comes with Helix: the
# tutorial's steady-state blocks are replaced by `use: saved` (as saved/build.jl
# does for its own check), and the steady state must be found in the folder
# and pass the verification on this machine. HYPOTHESIS under test: a steady
# state saved on one system and chip family verifies on another.
ENV["HELIX_PREWARM"] = "0"
using Helix
const YAML = Helix.YAML       # a dependency of Helix, not of the environment it is installed into

dir = Helix.saved_steady_states_dir()
stores = [splitext(f)[1] for f in readdir(dir) if endswith(f, ".helixss")]
isempty(stores) && error("no saved steady state in $dir")
root = joinpath(pkgdir(Helix), "tutorials")
tutorials = Dict(splitext(f)[1] => joinpath(r, f) for (r, _, fs) in walkdir(root) for f in fs
                 if endswith(f, ".yaml"))

n = 0
for name in stores
    haskey(tutorials, name) || continue
    doc  = YAML.load_file(tutorials[name]; dicttype = Dict{String, Any})
    host = haskey(doc, "steady_states") ? doc : get(doc, "calibration", Dict{String, Any}())
    ss   = host["steady_states"]
    for label in ("initial", "ending")
        haskey(ss, label) && (ss[label] = Dict{String, Any}("use" => "saved"))
    end
    copy_path = joinpath(mktempdir(), name * ".yaml")
    YAML.write_file(copy_path, doc)
    withenv("HELIX_LOG_DIR" => mktempdir()) do
        spec   = build_model(copy_path)
        chosen = Helix._load_saved_ss(spec, :initial).saved
        chosen == name || error("$name: `use: saved` chose `$chosen`")
        res = get_steady_state(spec)
        (res.diagnostics.initial.converged && res.diagnostics.ending.converged) ||
            error("$name: the saved steady state did not pass the verification on this machine")
    end
    println("INSTALL-TEST use: saved: ", name, " found and verified")
    global n += 1
end
n > 0 || error("none of the saved steady states in $dir belongs to a tutorial")
println("INSTALL-TEST use: saved: ", n, " of ", length(stores), " verified on ", Sys.MACHINE)
