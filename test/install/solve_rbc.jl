# solve_rbc.jl — solve the RBC tutorial from a script in an installed copy of
# Helix, and compare the result with the one recorded on the Mac.
#
#   julia --project=<environment> --threads=4 test/install/solve_rbc.jl
#   julia --project=. --threads=4 test/install/solve_rbc.jl --record   # rewrite the reference
#
# The reference holds, for every variable, its initial steady state and the
# largest absolute value of its impulse response to each shock. The two chip families agree
# to about 1e-9 (TODO.md, "x86 against Arm results"), so the tolerance is 1e-7.
ENV["HELIX_PREWARM"] = "0"
t_load = @elapsed using Helix
const JSON3 = Helix.JSON3     # a dependency of Helix, not of the environment it is installed into

const REF = joinpath(@__DIR__, "rbc_reference.json")
const TOL = 1e-7

model = joinpath(pkgdir(Helix), "tutorials", "rbc", "RBC-Tutorial.yaml")
path  = joinpath(mktempdir(), basename(model))
cp(model, path)
Base.cumulative_compile_timing(true)
c0 = Base.cumulative_compile_time_ns()[1]
t_solve = @elapsed solved = withenv("HELIX_LOG_DIR" => mktempdir()) do
    solve_model(build_model(path))
end
compile = (Base.cumulative_compile_time_ns()[1] - c0) / 1e9
solved isa Helix.SolvedModel || error("the RBC tutorial did not solve")

# For every variable: its initial steady state, and for each shock the largest
# absolute value of its impulse response ("Z/C": the response of C to Z).
ss  = solved.steady_states.initial.vars
got = Dict{String, Any}(
    "steady_state" => Dict(string(k) => Float64(v) for (k, v) in pairs(ss)),
    "irf_max_abs"  => Dict(string(shock, "/", var) => maximum(abs, series)
                           for (shock, by_var) in pairs(solved.irfs_by_shock)
                           for (var, series) in pairs(by_var)))

r(x) = round(x; digits = 1)
println("INSTALL-TEST solve RBC: load ", r(t_load), " s; first solve ", r(t_solve),
        " s, of which compile ", r(compile), " s")

if "--record" in ARGS
    open(io -> JSON3.pretty(io, got), REF, "w")
    println("recorded ", REF)
else
    ref = JSON3.read(read(REF, String), Dict{String, Dict{String, Float64}})
    worst = 0.0
    for part in ("steady_state", "irf_max_abs")
        Set(keys(ref[part])) == Set(keys(got[part])) ||
            error("$part: the variables differ from the reference")
        for (k, v) in ref[part]
            d = abs(got[part][k] - v) / max(1.0, abs(v))
            global worst = max(worst, d)
            d <= TOL || error("$part of $k: $(got[part][k]) against $v in the reference")
        end
    end
    println("INSTALL-TEST solve RBC: agrees with the Mac's reference; largest relative difference ", worst)
end
