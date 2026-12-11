# :lm damped least-squares step (_lm_augmented_qr / _lm_step).
# The σ/(σ²+λ) filter must (1) reproduce the plain solve on healthy systems,
# (2) produce a junk-free, pseudo-inverse-like step on a system with a
# machine-zero oblique null — the exact pathology that defeats lu-solve +
# post-hoc projection (1/σ_min amplification → Float64 cancellation).

@testset "NewtonRaphson — :lm augmented-QR damped step" begin
    n = 300
    A = spdiagm(0 => fill(2.0, n), 1 => fill(-0.9, n - 1), -1 => fill(-0.4, n - 1))
    b = [sin(0.9i) + 0.3cos(1.7i) for i in 1:n]

    @testset "healthy system: matches the plain solve" begin
        λ = (1e-6 * maximum(abs, A))^2
        y_lm = Helix._lm_step(Helix._lm_augmented_qr(A, λ), b, n)
        y_ex = A \ b
        @test norm(y_lm - y_ex) / norm(y_ex) < 1e-8      # bias ≈ λ/σ_min² « 1e-8
    end

    @testset "machine-zero null: junk filtered, healthy part exact" begin
        v = normalize!([sin(0.3i) + 0.1cos(2.1i) for i in 1:n])
        A2 = sparse(A * (I - (1 - 1e-14) * (v * v')))     # σ_min ≈ 1e-14·scale
        λ  = (1e-6 * maximum(abs, A2))^2

        # the disease, measured: the plain solve manufactures ~1/σ_min junk
        y_raw = lu(A2) \ b
        @test norm(y_raw) > 1e8

        # the cure: damped step is junk-free. Along the null the filter responds
        # with σ_min/(σ_min²+λ) ≈ σ_min/λ ≈ 2e-3·(uᵀb) — a DESIGNED tiny residue
        # (≈1e-4 here), thirteen orders below the 1/σ_min junk, not exactly the
        # truncated-pinv's zero. Test against the theory, not against zero.
        y_lm = Helix._lm_step(Helix._lm_augmented_qr(A2, λ), b, n)
        @test norm(y_lm) < 1e3
        @test abs(dot(v, y_lm)) < 1e-3 * norm(y_lm)       # σ_min/λ-sized, not 1/σ_min

        # healthy-subspace part matches the SVD-truncated pseudo-inverse ~exactly
        S = svd(Matrix(A2))
        y_pinv = sum((S.U[:, i]' * b / S.S[i]) * S.V[:, i] for i in 1:n-1)
        d_healthy = (y_lm - y_pinv) .- v .* dot(v, y_lm - y_pinv)
        @test norm(d_healthy) / norm(y_pinv) < 1e-8

        # and the residual it leaves equals the unreachable component only
        @test norm(A2 * y_lm - b) ≈ norm(A2 * y_pinv - b) rtol = 1e-9
    end
end
