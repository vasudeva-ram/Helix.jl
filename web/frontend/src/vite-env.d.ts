// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

/// <reference types="vite/client" />

declare module 'react-katex' {
  import { ReactNode } from 'react'
  interface KatexProps {
    math: string
    renderError?: () => ReactNode
  }
  export function InlineMath(props: KatexProps): JSX.Element
  export function BlockMath(props: KatexProps): JSX.Element
}

// KaTeX's CommonJS build (see src/lib/tutorialMarkdown.ts), typed as KaTeX.
declare module 'katex/dist/katex.js' {
  import katex from 'katex'
  export default katex
}

declare module '*.css' {
  const content: Record<string, string>
  export default content
}
