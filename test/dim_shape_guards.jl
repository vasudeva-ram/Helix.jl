# Transition-matrix conformability at parse time (typology App. B3, 2026-08-28).
#
# Before the fix the evaluation of a static matrix returned `nothing` for any
# non-n×n matrix, so a wrong-shaped STATIC matrix was misread as dynamic (and later
# died in the empty-probe classifier with a raw DimensionMismatch) and a
# wrong-shaped DYNAMIC matrix passed parsing entirely. Both are now
# HX_PARSE_MANUAL_PI :shape errors.
@testset "transition-matrix shape guard (a state written by hand)" begin
    base = read(joinpath(@__DIR__, "OneAsset_Test.yaml"), String)
    eblk = """
      - state: "e"
        description: "Idiosyncratic productivity"
        type: "exogenous"
        process: "rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.5)"
"""
    @assert occursin(eblk, base)
    manual(pi) = """
      - state: "e"
        type: "exogenous"
        grid: "[0.8, 1.2]"
        transition: "$pi"
"""
    mktempdir() do dir
        for (label, pi) in ("static 2×3"  => "[0.5 0.5 0.0; 0.5 0.5 0.0]",
                            "static 3×2"  => "[0.5 0.5; 0.5 0.5; 0.5 0.5]",
                            "dynamic 2×3" => "[1-w w 0.0; w 1-w 0.0]")
            path = joinpath(dir, replace(label, r"[^a-z0-9]" => "_") * ".yaml")
            write(path, replace(base, eblk => manual(pi)))
            @test_throws "HX-PARSE-MANUAL-PI" build_model_from_yaml(path; skip_compilation = true)
            @test_throws "an 2×2 matrix is expected" build_model_from_yaml(path; skip_compilation = true)
        end
        # Conforming static and dynamic matrices still parse.
        ok = joinpath(dir, "ok.yaml")
        write(ok, replace(base, eblk => manual("[0.9 0.1; 0.2 0.8]")))
        @test build_model_from_yaml(ok; skip_compilation = true) isa Helix.ModelSpec
        # (A matrix that reads model variables is checked at the guesses since
        # 2026-12-02; with `w` at its guess of 1, `[1-w w; w 1-w]` moves in a
        # fixed cycle and is refused.)
        okd = joinpath(dir, "okd.yaml")
        write(okd, replace(base, eblk => manual("[1-0.3*w 0.3*w; 0.3*w 1-0.3*w]")))
        @test build_model_from_yaml(okd; skip_compilation = true) isa Helix.ModelSpec
        cyc = joinpath(dir, "cyc.yaml")
        write(cyc, replace(base, eblk => manual("[1-w w; w 1-w]")))
        @test_throws "HX-PARSE-TRANSITION-GUESSES" build_model_from_yaml(cyc; skip_compilation = true)
    end
end
