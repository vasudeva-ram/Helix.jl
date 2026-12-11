# The indirect household Jacobian, J̅_ind = diagonal cumsum of JFI·JBI
# (`_assemble_indirect`). Since 2026-11-09 every period pair's block comes from
# one stacked dense product instead of one sparse product per pair (TODO.md §3,
# lever 3). The referee is the block loop it replaced, kept here verbatim: the
# two must agree to rounding (the summation order inside each block differs),
# and the new result may leave out only entries that are exactly zero.

# The block loop of 2026-04 to 2026-11-09, with T1 and Tv as arguments.
function _assemble_indirect_blockloop(JBI, JFI, T1::Int, Tv::Int)
    nJ    = size(JBI, 1)
    n_agg = nJ ÷ (Tv * T1)
    slice_rows(i) = vcat([(k-1)*T1*Tv + (i-1)*Tv .+ (1:Tv) for k in 1:n_agg]...)
    JFI_slices = [JFI[:, slice_rows(i)] for i in 1:T1]
    JBI_slices = [JBI[slice_rows(i), :] for i in 1:T1]
    blocks = Matrix{SparseMatrixCSC{Float64,Int}}(undef, T1, T1)
    for t in 1:T1
        JBI_t = JBI_slices[T1 - t + 1]
        for s in 1:T1
            inc = JFI_slices[T1 - s + 1] * JBI_t
            blocks[s, t] = (s ≥ 2 && t ≥ 2) ? inc + blocks[s-1, t-1] : inc
        end
    end
    return reduce(hcat, reduce(vcat, blocks[:, t]) for t in 1:T1)
end

# Same matrix up to rounding; the new pattern holds no stored zero and drops
# nothing the referee holds as a nonzero.
function _assembly_agrees(Jn, Jr; rtol = 1e-13)
    size(Jn) == size(Jr) || return false
    scale = max(maximum(abs, Jr; init = 0.0), 1e-300)
    maximum(abs, Jn - Jr; init = 0.0) <= rtol * scale || return false
    all(!iszero, nonzeros(Jn)) || return false
    In, Jn_, _ = findnz(Jn)
    kept = Set(zip(In, Jn_))
    Ir, Jr_, Vr = findnz(Jr)
    return all(iszero(v) || (i, j) in kept for (i, j, v) in zip(Ir, Jr_, Vr))
end

@testset "J̅_ind assembly — stacked products ≡ block loop (synthetic kernels)" begin
    rng = Xoshiro(20261109)
    for (T1, Tv, n_track, n_seed, n_x) in ((1, 1, 1, 1, 1), (2, 3, 1, 2, 3),
                                          (9, 4, 3, 4, 5), (7, 7, 2, 3, 6))
        nJ = n_track * T1 * Tv
        for dens in (0.05, 0.4, 1.0)
            JFI = sprand(rng, n_seed, nJ, dens)
            JBI = sprand(rng, nJ, n_x, dens)
            # a seeded row that reads no aggregate, an input the household ignores
            n_seed > 1 && (JFI[1, :] .= 0.0; dropzeros!(JFI))
            n_x > 1    && (JBI[:, n_x] .= 0.0; dropzeros!(JBI))
            Jr = _assemble_indirect_blockloop(JBI, JFI, T1, Tv)
            for buf in (1, 7, 1 << 25)        # grid chunks of 1, a few, all of Tv
                Jn = Helix._assemble_indirect(JBI, JFI, T1, Tv; max_buffer = buf)
                @test _assembly_agrees(Jn, Jr)
            end
        end
    end
    # nothing live on either side: an all-zero result of the right size
    J0 = Helix._assemble_indirect(spzeros(12, 2), sprand(rng, 3, 12, 0.5), 3, 2)
    @test size(J0) == (9, 6) && nnz(J0) == 0
    J0 = Helix._assemble_indirect(sprand(rng, 12, 2, 0.5), spzeros(3, 12), 3, 2)
    @test size(J0) == (9, 6) && nnz(J0) == 0
    # a layout that is not n_track·T1·Tv is refused, not misread
    @test_throws DimensionMismatch Helix._assemble_indirect(sprand(rng, 13, 2, 0.5),
                                                            sprand(rng, 3, 13, 0.5), 3, 2)
end

@testset "J̅_ind assembly — stacked products ≡ block loop (KS kernels, both seedings)" begin
    spec  = Helix.build_model_from_yaml(KS_YAML)
    ss    = Helix.get_steady_state(spec)
    model, sse = ss.model, ss.ss_ending
    T     = model.compspec.T
    Tv    = Helix.n_total(model.heterogeneity)
    endog = collect(Helix.vars_of_type(model, :endogenous))
    exk   = Helix.vars_of_type(model, :exogenous)
    xs    = repeat(Float64[sse.vars[k] for k in endog], T - 1)
    exo   = NamedTuple{exk}(Tuple(fill(Float64(sse.vars[k]), T - 1) for k in exk))
    tr    = Helix.build_transition_reduction(spec)
    seedings = isempty(tr.sequential_steps) ? (nothing,) : (nothing, tr.genuine_eq_indices)
    for seed in seedings
        Helix._restore_ss_warmstart!(model)
        JBI, JFI = Helix.getIntdJacobians(sse, xs, exo, model; seed_eq_indices = seed)
        Jr = _assemble_indirect_blockloop(JBI, JFI, T - 1, Tv)
        @test nnz(Jr) > 0
        @test _assembly_agrees(Helix._assemble_indirect(JBI, JFI, model), Jr)
        # grid chunks well below Tv give the same matrix
        @test _assembly_agrees(Helix._assemble_indirect(JBI, JFI, T - 1, Tv;
                                   max_buffer = 64 * (T - 1)), Jr)
    end
end
