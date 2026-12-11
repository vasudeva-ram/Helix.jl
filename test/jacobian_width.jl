# Jacobian width (levers 1 + 2 of the sequence-space Jacobian cost plan, TODO
# §3). JBI's backward pass carries only the endogenous columns the household
# block responds to (`_jbi_active_columns`, a one-period probe of `value_fn`),
# and JFI seeds only the equations that read a household aggregate
# (`_jfi_live_rows`). Both restrictions leave out exact zeros, so J̄ must be
# BITWISE identical to the one the unrestricted kernels build — in both JBI
# modes, since each mode's probe asks its own question (Dual partials for :ad,
# bitwise ±h outputs and warm start for :fd_secant).

import Helix: build_model_from_yaml, get_steady_state

@testset "Jacobian width — JFI live rows from the equation text" begin
    texts = ["A = Σ(a)",              # names the aggregated policy
             "Y = C + I",             # no household aggregate
             "K = A(-1)",             # the aggregate, not the policy
             "C = Σ(c) + c_rt",       # c inside Σ; c_rt is another symbol
             "B = Σ(phi(a) * a)",     # composite summand
             "x = ",                  # incomplete parse → kept
             "x = )"]                 # parse error → kept
    live(ts, aggs) = Helix._jfi_live_rows(ts, collect(1:length(ts)), aggs)
    @test live(texts, (:a, :c)) == BitVector([1, 0, 0, 1, 1, 1, 1])
    @test Helix._jfi_live_rows(texts, [2, 4], (:c,)) == BitVector([0, 1])
    Helix._JAC_WIDTH_RESTRICT[] = false
    try
        @test all(live(texts, (:a,)))
    finally
        Helix._JAC_WIDTH_RESTRICT[] = true
    end
end

@testset "Jacobian width — restricted J̄ ≡ unrestricted J̄, bitwise (KS)" begin
    spec = build_model_from_yaml(KS_YAML)
    ss   = get_steady_state(spec)
    eqs  = [eq.text for eq in ss.model.equations]
    bitwise(A, B) = size(A) == size(B) && isequal(findnz(A), findnz(B))
    for mode in ("ad", "fd_secant")
        withenv("HELIX_JBI_MODE" => mode) do
            J_on = Helix.get_jacobian(ss)
            w    = Helix._JAC_WIDTH_LAST[]
            # The household reads the prices only; every seeded row kept reads a Σ.
            @test Set(w.jbi_cols) == Set([:r, :w])
            @test all(r -> occursin("Σ(", eqs[r]), w.jfi_rows)
            Helix._JAC_WIDTH_RESTRICT[] = false
            J_off = try
                Helix.get_jacobian(ss)
            finally
                Helix._JAC_WIDTH_RESTRICT[] = true
            end
            @test nnz(J_on) > 0
            @test bitwise(J_on, J_off)
        end
    end
end
