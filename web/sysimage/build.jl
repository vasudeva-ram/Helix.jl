# build.jl — build a Helix sysimage: a Julia image that starts with the
# packages and Helix's machinery already compiled
# (Docs/hosting_plan.md §3; measurements and traps in
# Docs/hosting_measurements.md, "A sysimage for the workers").
#
#   julia --project=web/sysimage web/sysimage/build.jl [options]
#
#   --output PATH      the image (default: web/helix_sysimage.<so|dylib|dll>,
#                      which web/serve.jl and web/start.sh use when present)
#   --packages-only    leave Helix out: the image holds the packages Helix
#                      uses, and Helix loads from its own package image on top
#                      (the split image, hosting_plan §3 option 7)
#   --trace FILE       use the filtered trace of an earlier build (skips
#                      steps 1 and 2)
#   --keep-trace FILE  keep this build's filtered trace there
#   --trace-only       stop after step 2 (with --keep-trace)
#   --cpu-target T     the CPU level the image is compiled for (default:
#                      JULIA_CPU_TARGET, else this machine's CPU)
#
# HELIX_SYSIMAGE_TUTORIALS picks the workload's tutorials (trace_workload.jl);
# JULIA_IMAGE_THREADS the threads that compile the image.
#
# Three steps:
# 1. Run the workload (trace_workload.jl) in an ordinary process with
#    --trace-compile, which records every method the process compiles.
# 2. Drop every recorded signature that names a model's generated function (a
#    RuntimeGeneratedFunction type). Its body does not exist while the image
#    is written, so a broken fallback would be saved, and a worker that built
#    the same model then failed in Enzyme ("Unknown object of type Expr"; Helix
#    used Enzyme until 2026-11-01 — without it the fallback ran correctly,
#    Docs/hosting_measurements.md).
# 3. Compile the rest into the image with PackageCompiler. No Helix code runs
#    in the image-writing process: run there, it segfaulted (2026-10-17).
#
# Memory: step 3 needs about 25 GB on macOS (most of it compressed) and about
# 36 GB of memory plus swap on Linux.

using PackageCompiler
import TOML

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const RGF_LINE = r"RuntimeGeneratedFunction\{|_RGF_ModTag"

say(x...) = (println("[sysimage] ", x...); flush(stdout))

function parse_options(args)
    opts = Dict{String, Any}("packages-only" => false, "trace-only" => false)
    i = 1
    while i <= length(args)
        a = args[i]
        if a in ("--packages-only", "--trace-only")
            opts[a[3:end]] = true
        elseif a in ("--output", "--trace", "--keep-trace", "--cpu-target")
            i < length(args) || error("$a needs a value")
            i += 1
            opts[a[3:end]] = args[i]
        else
            error("unknown option $a (the options are listed at the top of $(@__FILE__))")
        end
        i += 1
    end
    return opts
end

# Steps 1 and 2: the workload's compiled signatures, without the models' own
# generated functions.
function trace_workload(out::String)
    raw = tempname() * "_trace_raw.jl"
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    # --pkgimages=no: every package method the workload compiles is traced, not
    # only those missing from the package images (what PackageCompiler's own
    # precompile_execution_file does). The workload runs its own warm-up.
    cmd = `$julia --startup-file=no --project=$ROOT --pkgimages=no --compile=all
           --trace-compile=$raw $(joinpath(@__DIR__, "trace_workload.jl"))`
    run(addenv(cmd, "HELIX_PREWARM" => "0"))
    lines = readlines(raw)
    kept = filter(l -> !occursin(RGF_LINE, l), lines)
    write(out, join(kept, "\n"), "\n")
    rm(raw; force = true)
    say("trace: $(length(lines)) signatures, $(length(kept)) kept")
    return out
end

function main(args)
    opts = parse_options(args)
    ext = Sys.isapple() ? "dylib" : Sys.iswindows() ? "dll" : "so"
    output = abspath(get(opts, "output", joinpath(ROOT, "web", "helix_sysimage.$ext")))
    cpu_target = get(opts, "cpu-target", get(ENV, "JULIA_CPU_TARGET", "native"))

    # The packages Helix uses (its [deps]: HTTP and JSON3 for the server are
    # among them), or those and Helix.
    deps = sort!(collect(keys(TOML.parsefile(joinpath(ROOT, "Project.toml"))["deps"])))
    packages = opts["packages-only"] ? deps : ["Helix", "HTTP", "JSON3"]

    trace = if haskey(opts, "trace")
        abspath(opts["trace"])
    else
        t0 = time()
        tr = trace_workload(abspath(get(opts, "keep-trace", tempname() * "_trace.jl")))
        say("steps 1–2: $(round(time() - t0, digits = 1)) s")
        tr
    end
    if opts["trace-only"]
        haskey(opts, "keep-trace") || error("--trace-only needs --keep-trace")
        say("trace kept at $trace")
        return nothing
    end

    # The image-writing process loads Helix (unless --packages-only); its
    # `using`-time warm-up would run Helix code there, which must not happen
    # (the segfault above; with Enzyme, also Enzyme.jl #681).
    ENV["HELIX_PREWARM"] = "0"
    t = @elapsed create_sysimage(packages;
        project                    = ROOT,
        sysimage_path              = output,
        cpu_target                 = String(cpu_target),
        precompile_statements_file = trace)
    say("step 3: $(round(t, digits = 1)) s; $(output) $(round(filesize(output) / 2^30, digits = 2)) GB")
    say(opts["packages-only"] ? "packages only: $(join(packages, ", "))" : "packages and Helix")
    return nothing
end

main(ARGS)
