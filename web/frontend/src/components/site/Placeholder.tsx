// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import React from 'react'

// A marked placeholder for content the author owes (OPEN-ITEMS §A): the
// citation block, the credits, the author note. Rendered exactly as the
// canvas shows — an amber "worth a look" block — never filled with invented
// text. The page around it is finished, so the fill is a paste.
export default function Placeholder({ label = 'Placeholder', children }: { label?: string; children: React.ReactNode }) {
  return (
    <div className="border border-status-lookrule bg-status-lookbg rounded-wp-lg px-4 py-3">
      <div className="font-plexmono text-[11px] uppercase tracking-[0.12em] text-status-looktext mb-1.5">{label}</div>
      <div className="text-[15px] leading-[1.65] text-status-looktext">{children}</div>
    </div>
  )
}
