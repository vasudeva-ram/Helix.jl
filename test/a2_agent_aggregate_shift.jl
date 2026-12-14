# a2_agent_aggregate_shift.jl — a lag or lead of an aggregate variable in the
# equation of an agent on a grid (students' final projects, 2026-12-09; LAUNCH.md
# section 3, step A2).
#
# `β * Dw(+1) * Vb(+1) + μ = λ` was read with `Dw` at the current period, without
# a message: the response of output on impact was -1.21% where the right answer
# is -0.18%. It is refused (Vasudeva, 2026-12-11), and the message gives the way
# round: `DwF = Dw(+1)` among the aggregates, and `DwF` in the agent's equation.

@testset "A2: a shifted aggregate in the equation of an agent on a grid" begin
    oah = joinpath(@__DIR__, "..", "tutorials", "one-asset-hank", "OneAssetHANK-Tutorial.yaml")
    txt = read(oah, String)
    dir = mktempdir()
    function checked(name, old, new)
        count(old, txt) == 1 || error("a2_agent_aggregate_shift.jl: $(repr(old)) is not found once in the one-asset tutorial — update this test")
        f = joinpath(dir, name); write(f, replace(txt, old => new))
        return check_model(f)
    end
    euler  = "expression: \"β * Vb(+1) + μ = λ\""
    budget = "expression: \"c + b = (1 + r)*b(-1) + (w*n*e) + (D*e) - (Tax*e)\""

    @test check_model(oah) == (ok = true,)

    # A lead of an aggregate in a first-order condition.
    r = checked("lead.yaml", euler, "expression: \"β * (1 + r(+1)) * Vb(+1) + μ = λ\"")
    @test !r.ok && r.id == "HX-PARSE-AGENT-AGG-SHIFT"
    @test occursin("r(+1)", r.message) && occursin("a lead of", r.message)

    # A lag of an aggregate in a constraint.
    r = checked("lag.yaml", budget, "expression: \"c + b = (1 + r(-1))*b(-1) + (w*n*e) + (D*e) - (Tax*e)\"")
    @test !r.ok && r.id == "HX-PARSE-AGENT-AGG-SHIFT"
    @test occursin("r(-1)", r.message) && occursin("a lag of", r.message)

    # The agent's own timing is untouched, and so is every tutorial.
    for (root, _, files) in walkdir(joinpath(@__DIR__, "..", "tutorials")), f in files
        endswith(f, ".yaml") || continue
        res = check_model(joinpath(root, f))
        @test res.ok || res.id != "HX-PARSE-AGENT-AGG-SHIFT"
    end

    # The message names the way round.
    txt_do = join(Helix.MESSAGE_REGISTRY["HX-PARSE-AGENT-AGG-SHIFT"]["do"], " ")
    @test occursin("{aux} = {ref}", txt_do)

    # A throw that no trial point can cause is reported, not turned into the penalty.
    @test Helix._is_programming_error(DimensionMismatch("a product of two 200 × 7 matrices"))
    @test !Helix._is_programming_error(DomainError(-1.0))
end
