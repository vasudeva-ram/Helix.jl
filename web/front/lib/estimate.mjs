// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// estimate.mjs — the memory a model needs to solve, estimated from its parsed
// file before a worker is started (Vasudeva
// 2026-10-29). The front has no Helix, so the estimate reads
// only the file's shape:
//
//   GB ≈ 2.8 + Σ_blocks [ 1.4 · cells · T / 10⁶ + 2.0 · max(0, M − 1) ]
//
// cells = the household grid's points (the product of every state's size),
// T = the horizon, M = the block's inequality constraints (2^M KKT branches).
// Fitted to the peaks of a worker on Railway (its proportional set size, which
// the host agent counts; x86, one solve at a time;
// 2026-11-05): the ten tutorials, two-asset at twice its grid and at
// T = 600, one-asset HANK at T = 600, NK2 and RBC at T = 1000. A worker holds
// about 2.0 GB at rest; 2.8 covers every model without a household grid (NK2 at
// T = 1000: 2.6). Each million grid points × periods adds about 1.3 GB (the
// grid and the horizon alike: two-asset at twice its grid and at T = 600 both
// peaked at 12.2); the block's Σ outputs made no difference (labor search, five,
// as two-beta, four). Two-asset, the one model with two constraints, needs about
// 2 GB beyond its grid. The estimate stays above every measured peak, by 0.6 to
// 1.5 GB (two-asset 9.2 for 8.4, at twice its grid 13.6 for 12.1, labor search
// and two-beta 5.7 for 4.8). Two-asset at four times its grid (estimate 22.4)
// was ended by the worker memory limit at 20.4 GB, still rising.
//
// The front uses it twice: a model above the largest a worker may use is
// refused before any worker starts (HX-SITE-MODEL-LARGE), and each solve tells
// the host agent how much memory to hold for it (X-Helix-Need-MB).

const BASE_GB = 2.8
const PER_MILLION_GB = 1.4          // per million grid points × periods
const PER_EXTRA_CONSTRAINT_GB = 2.0 // per inequality constraint beyond the first
const DEFAULT_T = 150       // Helix's default horizon (src/ModelParser.jl)

const count = v => (Array.isArray(v) ? v.length : null)

// The number of points in a written vector or matrix: "[1.0, 0.0]" → 2,
// "[1-f f; s 1-s]" → 2 rows.
function writtenSize(text) {
  if (typeof text !== 'string') return null
  const inner = text.replace(/^[^[]*\[/, '').replace(/\][^\]]*$/, '').trim()
  if (inner === '') return null
  if (inner.includes(';')) return inner.split(';').length
  return inner.split(/[,\s]+/).filter(Boolean).length
}

// The `n` of a function call written in a field: "double_exponential(n = 200,
// grid_min = 0.0, grid_max = 200.0)" → 200. A call without a whole number for
// `n` (a parameter's name, a function of the user's own) gives null.
function calledSize(text) {
  if (typeof text !== 'string') return null
  const m = text.match(/^\s*[\p{L}_][\p{L}\p{N}_!]*\s*\((?:.*[,;(])?\s*n\s*=\s*(\d+)\s*[,)]/su)
  return m ? Number(m[1]) : null
}

// The number of points of one value of `grid:`: a call, a YAML list, or a
// vector written as text.
const isCall = g => typeof g === 'string' && /^\s*[\p{L}_][\p{L}\p{N}_!]*\s*\(/u.test(g)
const gridSize = g => (isCall(g) ? calledSize(g) : count(g) ?? writtenSize(g))

/** A household state's number of points; a state without a grid counts as one.
    A state has `grid:` (one vector, or several named vectors of one length),
    and an exogenous state has `transition:` beside it or `process:` in place
    of both (decision 13, 2026-12-02). */
export function stateSize(s) {
  const g = s?.grid
  const named = g && typeof g === 'object' && !Array.isArray(g) ? Object.values(g)[0] : null
  return calledSize(s?.process) ?? gridSize(named ?? g) ??
         count(s?.labels) ?? count(s?.equilibrium_distribution) ??
         (isCall(s?.transition) ? null : writtenSize(s?.transition)) ?? 1
}

function horizon(doc) {
  const cs = doc?.solution?.computational_params ?? doc?.computational_params
  const list = Array.isArray(cs) ? cs : cs && typeof cs === 'object' ? [{ param: 'T', value: cs.T }] : []
  const T = Number(list.find(p => p?.param === 'T')?.value)
  return Number.isFinite(T) && T > 0 ? T : DEFAULT_T
}

/** The estimate for a parsed model file: { gb, T, blocks }. A file that does not parse gets the base. */
export function estimateModel(doc) {
  const T = horizon(doc)
  const raw = doc?.agents ?? []
  const blocks = (Array.isArray(raw) ? raw : Object.values(raw ?? {}))
    .filter(b => b && typeof b === 'object' && Array.isArray(b.state_spec ?? b.states))
    .map(b => {
      const states = b.state_spec ?? b.states
      const cells = states.reduce((n, s) => n * stateSize(s), 1)
      const M = (b.constraints ?? []).filter(c => /[<>]=/.test(String(c?.expression ?? ''))).length
      const gb = PER_MILLION_GB * (cells * T / 1e6) + PER_EXTRA_CONSTRAINT_GB * Math.max(0, M - 1)
      return { name: b.agent_name ?? null, cells, constraints: M, gb }
    })
  const gb = BASE_GB + blocks.reduce((s, b) => s + b.gb, 0)
  return { gb: Math.round(gb * 10) / 10, T, blocks }
}
