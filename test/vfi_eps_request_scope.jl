# vfi_eps_request_scope.jl — the ε_vfi ladder request belongs to ONE steady-state
# search (2026-09-25). It used to be a single process-wide `Ref`, so a second
# search running at the same time (the background prewarm's synthetic model)
# set the first one's inner tolerance mid-flight: the website's Krusell-Smith
# steady state moved in its last bits whenever the prewarm overlapped it.
# `find_ss` now binds its own `SearchState`; household solves read the state of the
# search they run under.
using Test
import Helix
import Helix: build_model_from_yaml, find_ss
using Base.ScopedValues: with

@testset "ε_vfi ladder request is per search" begin
    @testset "no search ⇒ full tolerance, and no writes" begin
        @test Helix._vfi_eps_request() == 0.0
        @test_throws "outside a steady-state search" Helix._vfi_eps_request!(1e-6)
        @test Helix._vfi_eps_request() == 0.0
    end

    @testset "KKT notices: each search reads its own stash (Phase 3a)" begin
        # Outside a search a household solve writes nothing, and nothing is read.
        Helix._kkt_stash!([(1, 1, 1.0)], 1)
        @test Helix._kkt_fallbacks_now() == Tuple{Int,Int,Float64}[]
        with(Helix._SEARCH_STATE => Helix.SearchState()) do
            Helix._kkt_stash!([(1, 1, 1e-3)], 1)
            Helix._nocol_stash!(["Bool[0, 1]"])
            other = fetch(Threads.@spawn with(Helix._SEARCH_STATE => Helix.SearchState()) do
                Helix._kkt_stash!(Tuple{Int,Int,Float64}[], 0)     # a clean concurrent search
                Helix._nocol_stash!(String[])
                (Helix._SEARCH_STATE[].kkt_genuine, Helix._kkt_fallbacks_now())
            end)
            @test other == (0, Tuple{Int,Int,Float64}[])
            st = Helix._SEARCH_STATE[]
            @test st.kkt_genuine == 1                            # untouched by the other
            @test Helix._kkt_fallbacks_now() == [(1, 1, 1e-3)]
            @test st.branch_nocol == ["Bool[0, 1]"]
        end
    end

    @testset "two searches' cells are isolated" begin
        with(Helix._SEARCH_STATE => Helix.SearchState()) do
            Helix._vfi_eps_request!(1e-3)
            other = fetch(Threads.@spawn with(Helix._SEARCH_STATE => Helix.SearchState()) do
                before = Helix._vfi_eps_request()          # a fresh search sees 0.0
                Helix._vfi_eps_request!(1e-5)
                (before, Helix._vfi_eps_request())
            end)
            @test other == (0.0, 1e-5)
            @test Helix._vfi_eps_request() == 1e-3             # untouched by the other
            # a task spawned INSIDE this search (threaded work) shares its cell
            @test fetch(Threads.@spawn Helix._vfi_eps_request()) == 1e-3
        end
        @test Helix._vfi_eps_request() == 0.0
    end

    spec = build_model_from_yaml(joinpath(@__DIR__, "..", "tutorials",
                                          "krusell_smith", "KrusellSmith-Tutorial.yaml"))
    ss_alone, _, d_alone = find_ss(spec, spec.ss_initial, "alone")
    @test d_alone.converged
    @test d_alone.kkt_fallbacks isa Vector{Tuple{Int,Int,Float64}}   # the accepted point's cells
    @test Helix._vfi_eps_request() == 0.0                      # nothing left behind

    if Threads.nthreads() > 1
        @testset "a concurrent search cannot move this one's steady state" begin
            # The prewarm's synthetic model searches on another thread while the
            # subject searches here. Before the fix this moved the subject's bits.
            path = joinpath(mktempdir(), "intruder.yaml")
            write(path, Helix._PREWARM_YAML)
            intruder = build_model_from_yaml(path)
            with(Helix.FLOW_QUIET => true) do          # warm it: compile outside the overlap
                find_ss(intruder, intruder.ss_initial, "intruder")
            end
            done = Threads.Atomic{Int}(0)
            stop = Threads.Atomic{Bool}(false)
            t = Threads.@spawn with(Helix.FLOW_QUIET => true) do
                while !stop[] && done[] < 200
                    find_ss(intruder, intruder.ss_initial, "intruder")
                    Threads.atomic_add!(done, 1)
                end
            end
            timedwait(() -> done[] ≥ 1, 300.0)          # it is searching back to back now
            n0 = done[]
            ss_busy, _, d_busy = try
                find_ss(spec, spec.ss_initial, "busy")
            finally
                stop[] = true
            end
            n1 = done[]
            wait(t)
            @test n1 > n0                                     # intruder searches ran DURING it
            @test d_busy.converged
            @test d_busy.point == d_alone.point                 # bit-identical
            @test all(ss_busy.vars[k] === ss_alone.vars[k] for k in keys(ss_alone.vars))
        end
    end
end
