# Kernel-null detection + projection (_detect_null_dirs / NewtonRaphsonHANK null_dirs).
# Pure linear algebra — no model build, runs in the fast suite.
#
# The detector must (1) return empty on a healthy matrix (the default-:auto path
# is then a strict no-op), (2) recover an OBLIQUE machine-zero null pair (right
# and verified left) that the zero-column scan cannot see, (3) never truncate a
# genuine-but-small mode (conservative rtol), and (4) respect axis deflation.

@testset "NewtonRaphson — oblique kernel detection + projection" begin
    n = 300
    # Healthy, well-conditioned banded matrix (diagonally dominant, nonsymmetric).
    A = spdiagm(0 => fill(2.0, n), 1 => fill(-0.9, n - 1), -1 => fill(-0.4, n - 1))
    luA = lu(A)

    @testset "healthy matrix → no directions (no-op path)" begin
        V, U, σv, σu = Helix._detect_null_dirs(A, luA)
        @test size(V, 2) == 0
        @test size(U, 2) == 0
    end

    @testset "oblique exact null → right + verified left recovered" begin
        # Kill one oblique direction: A2 = A·(I − c·vvᵀ), c = 1 − 1e-14
        # ⇒ right null ≈ v (σ ≈ 1e-14·‖Av‖), left null ≈ normalize(A⁻ᵀv).
        v = normalize!([sin(0.3i) + 0.1cos(2.1i) for i in 1:n])
        A2 = sparse(A * (I - (1 - 1e-14) * (v * v')))
        luA2 = lu(A2)
        V, U, σv, σu = Helix._detect_null_dirs(A2, luA2)

        @test size(V, 2) == 1
        @test abs(dot(V[:, 1], v)) > 0.9999          # right null direction recovered
        @test σv[1] < 1e-10 * maximum(abs, A2)

        @test size(U, 2) == 1                        # left partner found AND verified
        @test norm(A2' * U[:, 1]) < 1e-8 * maximum(abs, A2)

        # projection algebra: step loses exactly its kernel component
        y  = [sin(1.7i) + 0.2cos(0.9i) for i in 1:n]
        y2 = y .- V * (V' * y)
        @test abs(dot(y2, V[:, 1])) < 1e-12 * norm(y)
        @test norm(y2 .- (y .- V[:, 1] .* dot(V[:, 1], y))) < 1e-12 * norm(y)
    end

    @testset "genuine-but-small mode is NOT truncated (conservative rtol)" begin
        # Same construction but c = 1 − 1e-6: σ_small ≈ 1e-6·‖Av‖ — five orders
        # above the 1e-10 relative threshold. Must return empty.
        v = normalize!([sin(0.3i) + 0.1cos(2.1i) for i in 1:n])
        A3 = sparse(A * (I - (1 - 1e-6) * (v * v')))
        V, U, _, _ = Helix._detect_null_dirs(A3, lu(A3))
        @test size(V, 2) == 0
    end

    @testset "axis deflation: pinned zero-ish columns are not re-reported" begin
        # Column 7 numerically zero (the null_cols mechanism's case, kept
        # factorable via a tiny entry): with deflate_cols=[7] the detector must
        # look past it and find nothing else.
        A4 = copy(A); A4[:, 7] .= 0.0; A4[7, 7] = 1e-13
        V, U, _, _ = Helix._detect_null_dirs(sparse(A4), lu(sparse(A4));
                                             deflate_cols = [7])
        @test size(V, 2) == 0
    end

    @testset "user-supplied basis: left partners found via seed_V" begin
        v = normalize!([sin(0.3i) + 0.1cos(2.1i) for i in 1:n])
        A2 = sparse(A * (I - (1 - 1e-14) * (v * v')))
        seed = reshape(collect(v), n, 1)
        V, U, σv, _ = Helix._detect_null_dirs(A2, lu(A2); seed_V = seed)
        @test size(V, 2) == 1 && V === seed
        @test size(U, 2) == 1
        @test norm(A2' * U[:, 1]) < 1e-8 * maximum(abs, A2)
    end
end
