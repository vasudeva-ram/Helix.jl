// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useCallback, useState, type ReactNode, type RefObject } from 'react'

// Hover callouts for the Results figures (TODO §5 polish run, 2026-08-18):
// pointer over a chart shows a small Working-Paper card with the value at the
// nearest data point. The card and the guide line are HTML overlays on the
// chart's container — nothing is drawn into the SVG, so PNG exports stay
// clean. All data is client-side; each chart decides what "nearest" means
// (period index, grid value, ridge band) and hands the card its lines.

export interface HoverPoint {
  vx: number // pointer in viewBox units
  vy: number
  cx: number // pointer in container pixels
  cy: number
  cw: number // container size in pixels
  ch: number
  sx: number // pixels per viewBox unit
  sy: number
}

/** Tracks the pointer over an SVG drawn with a fixed viewBox (W × H). */
export function useChartHover(svgRef: RefObject<SVGSVGElement>, W: number, H: number) {
  const [pt, setPt] = useState<HoverPoint | null>(null)
  const onMouseMove = useCallback(
    (e: React.MouseEvent) => {
      const svg = svgRef.current
      if (!svg) return
      const r = svg.getBoundingClientRect()
      if (r.width === 0 || r.height === 0) return
      const sx = r.width / W
      const sy = r.height / H
      const cx = e.clientX - r.left
      const cy = e.clientY - r.top
      setPt({ vx: cx / sx, vy: cy / sy, cx, cy, cw: r.width, ch: r.height, sx, sy })
    },
    [svgRef, W, H],
  )
  const onMouseLeave = useCallback(() => setPt(null), [])
  return { pt, handlers: { onMouseMove, onMouseLeave } }
}

/** Nearest index in a monotone array of pixel positions to a pointer x. */
export function nearestIndex(pxs: number[], vx: number): number {
  let best = 0
  let bestD = Infinity
  for (let i = 0; i < pxs.length; i++) {
    const d = Math.abs(pxs[i] - vx)
    if (d < bestD) {
      bestD = d
      best = i
    }
  }
  return best
}

/**
 * The card. `x` is the guide line's position in container pixels (omit for
 * no line); the card sits to the right of it and flips left near the edge.
 * `top`/`bottom` bound the guide line (container pixels).
 */
export function ChartCallout({
  x,
  y,
  cw,
  top,
  bottom,
  children,
}: {
  x?: number
  y: number
  cw: number
  top?: number
  bottom?: number
  children: ReactNode
}) {
  const flip = x != null && x > cw * 0.62
  const left = x ?? 0
  return (
    <>
      {x != null && (
        <div
          className="pointer-events-none absolute w-px bg-ink/30"
          style={{ left: x, top: top ?? 0, height: Math.max(0, (bottom ?? 0) - (top ?? 0)) }}
        />
      )}
      <div
        className="pointer-events-none absolute z-10 rounded-sm border border-paper-rule bg-paper/95 px-2 py-1 shadow-sm font-plexmono text-[11.5px] leading-[1.45] text-ink whitespace-nowrap"
        style={{
          left: flip ? undefined : left + 10,
          right: flip ? cw - left + 10 : undefined,
          top: Math.max(0, y - 14),
        }}
      >
        {children}
      </div>
    </>
  )
}

export const fmtCallout = (v: number, digits = 3): string => {
  // Below 1e-9 a number is shown as 0 (NEAR_ZERO in ss.tsx).
  if (Math.abs(v) < 1e-9) return '0'
  const a = Math.abs(v)
  if (a >= 1e5 || a < 1e-4) return v.toExponential(2)
  return String(Number(v.toPrecision(digits + 1)))
}
