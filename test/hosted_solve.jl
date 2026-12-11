# hosted_solve.jl — a hosted solve reads the model file and nothing else
# (LAUNCH Track B1, 2026-10-02; the user's default-deny gate, TODO §5).
#
# Under `Helix.HOSTED_SOLVE` (set by the web server unless it was started with
# `--local`), a `function_file:` and a `use:` entry stop the build before the
# parser reads either. The function file used here creates a file when it is
# included, so the test sees whether its code ran.
using Test
import Helix

function _hs_id(f)
    try
        f(); return :passed
    catch e
        m = match(r"error code: (HX-[A-Z0-9-]+)", sprint(showerror, e))
        return m === nothing ? Symbol(sprint(showerror, e)) : Symbol(m.captures[1])
    end
end

@testset "hosted solves: the model file stands alone" begin
    src  = read(joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml"), String)
    dir  = mktempdir()
    flag = joinpath(dir, "ran")
    write(joinpath(dir, "fns.jl"), "touch($(repr(flag)))\n")

    function model_with(edit, file)
        text = edit(src)
        @assert text != src "the edit did not apply"
        path = joinpath(dir, file); write(path, text)
        return path
    end
    build(path) = Helix.build_model_from_yaml(path; skip_compilation = true)
    hosted(f) = Base.ScopedValues.with(f, Helix.HOSTED_SOLVE => true)

    with_ff  = model_with(s -> replace(s, "name: \"RBC (representative agent)\"" =>
                                          "name: \"RBC\"\nfunction_file: \"fns.jl\""; count = 1),
                          "with_ff.yaml")
    with_use = model_with(s -> replace(s, "    initial:\n" => "    initial:\n      use: baseline_ss\n";
                                       count = 1), "with_use.yaml")

    # What the server reads before a job exists — the lowered file, both layouts.
    lowered(path) = Helix.lower_model_yaml(Helix.YAML.load_file(path))
    @test Helix.hosted_refusal(lowered(joinpath(@__DIR__, "..", "tutorials", "rbc",
                                                "RBC-Tutorial.yaml"))) === nothing
    @test Helix.hosted_refusal(lowered(with_ff)) == (:HX_SITE_FUNCTION_FILE, (; file = "fns.jl"))
    @test Helix.hosted_refusal(lowered(with_use)) == (:HX_SITE_USE, (; label = "initial"))
    @test Helix.hosted_refusal("not a mapping") === nothing

    # Hosted: refused, and the function file's code never runs.
    @test hosted(() -> _hs_id(() -> build(with_ff))) === Symbol("HX-SITE-FUNCTION-FILE")
    @test !isfile(flag)
    # The refusal comes before the `use:`/`fixed:` exclusivity check.
    @test hosted(() -> _hs_id(() -> build(with_use))) === Symbol("HX-SITE-USE")

    # Not hosted (REPL, script, `--local` server): the same files behave as before.
    @test _hs_id(() -> build(with_ff)) === :passed
    @test isfile(flag)
    @test _hs_id(() -> build(with_use)) === Symbol("HX-PARSE-USE-EXCLUSIVE")

    # The refusals render with their values.
    msg = Helix.helix_msg(:HX_SITE_FUNCTION_FILE; file = "MyFunctions.jl")
    @test occursin("`MyFunctions.jl`", msg) && !occursin(r"\{\w+\}", msg)
    msg = Helix.helix_msg(:HX_SITE_USE; label = "ending")
    @test occursin("ending steady state", msg) && !occursin(r"\{\w+\}", msg)
end
