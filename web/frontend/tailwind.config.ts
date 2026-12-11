import type { Config } from 'tailwindcss'

// "Working Paper" theme — web/site-design/Helix design notes.md §3.
// Spectral carries display and prose; IBM Plex Mono carries UI labels, code
// and equations-as-typed. One accent (oxblood), paper surfaces, hairlines.
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    // §2.11: three width breakpoints, which are widths and not devices.
    //   <760px      one column, both rails become the menu sheet
    //   760–1180px  right rail drops, left rail stays
    //   ≥1180px     both rails
    screens: {
      sm: '640px',
      md: '760px',
      lg: '1024px',
      rail: '760px',
      rails: '1180px',
      xl: '1280px',
    },
    extend: {
      fontFamily: {
        sans: ['Spectral', 'Georgia', 'serif'],
        mono: ['IBM Plex Mono', 'ui-monospace', 'SFMono-Regular', 'monospace'],
        spectral: ['Spectral', 'Georgia', 'serif'],
        plexmono: ['IBM Plex Mono', 'ui-monospace', 'SFMono-Regular', 'monospace'],
        // UI text in the builder (dropdowns, notes): the sans face the
        // design sheet inherits. Never for prose, never for symbols.
        ui: ['Public Sans', 'system-ui', '-apple-system', 'Segoe UI', 'sans-serif'],
        // What the user writes in the form — symbols, expressions, values,
        // names, descriptions — set upright (Vasudeva, 2026-11-13: a face of
        // its own says "you wrote this", not the form).
        user: ['Literata', 'Georgia', 'serif'],
      },
      colors: {
        paper: {
          ground:  '#faf7f1',   // the page
          DEFAULT: '#fffdf8',   // primary surface (top bar, footer, panels)
          2:       '#fcfaf5',   // secondary surface (verbatim blocks)
          strip:   '#f2ece0',   // printed-output header strip (34b)
          chip:    '#f4efe4',   // neutral chip fill (32a)
          inner:   '#efe9db',   // inner rules
          inner2:  '#e8e1d2',
          rule:    '#e3dccd',   // hairlines
          mute:    '#a09484',   // faint ink (comments, prompts, eyebrows)
          // Builder fields (design sheet, Build page 2026-09-19)
          field:   '#b5aa9a',   // field border at rest (darker since 2026-12-03, Vasudeva: a field must not look as faint as its example text)
          button:  '#cfc5b6',   // quiet button border (Add variable)
          cross:   '#c2b8a7',   // the delete ×
          disabled:'#d9d2c4',   // flat fill for a disabled control (no alpha)
          table:   '#b9ada0',   // the rule above a table's heading row; an empty section's ring
        },
        ink: {
          DEFAULT: '#23201c',   // headings, current-page marks
          body:    '#4a453d',   // body prose
          muted:   '#6b6459',   // secondary prose, rail items
          faint:   '#8f8879',
          code:    '#3a352e',   // verbatim text
          nav:     '#4e4941',   // top-bar links
          number:  '#b9ada0',   // row numerals
          // Column headings and field labels of the workspace form (form
          // redesign, 2026-11-14): paper.mute measures 2.85:1 on paper, this
          // about 4.6:1. paper.mute itself is unchanged for the other pages.
          label:   '#4a453d',   // darker since 2026-12-03 (was #766e62): a label must not look like a field's example text
        },
        oxblood: {
          DEFAULT: '#8c2f28',
          tint:    '#f7ece9',
          border:  '#e0c4c0',
          deep:    '#7a2822',   // hover on an oxblood fill (flat; no alpha anywhere)
          underline: '#d3b6b2', // underline under an oxblood reference link
        },
        // The second colour (About Helix trial, version A, Vasudeva 2026-12-03):
        // a deep blue-green beside the oxblood, and two tinted bands that
        // divide a page. Try it on About first; adopt site-wide if it holds.
        sea: {
          DEFAULT: '#1f5c58',
          tint:    '#e7f0ee',
          border:  '#b9d2cd',
        },
        band: {
          warm:     '#f5eee2',
          warmrule: '#e6dccb',
          cool:     '#ecf2f0',
          coolrule: '#d3e1dd',
        },
        status: {
          complete: '#7f9e6f',
          look:     '#c9a44a',
          lookbg:   '#fdf9ee',
          lookrule: '#e0cfa8',
          looktext: '#96803f',
          blocks:   '#a8443a',
          blockstint: '#fbefed', // a failed check: the message box, the dot's halo
          blocksrule: '#e8c3be', // a failed check: the section's border, the box's border
          passed:   '#4f6b43',   // "The checks passed."
        },
        // Legacy blue — still referenced by the Build form until the 17b skin
        // pass; do not add new uses.
        helix: {
          50:  '#f0f4ff',
          100: '#dde6ff',
          200: '#c3d1ff',
          300: '#9db1ff',
          400: '#7488ff',
          500: '#5161f8',
          600: '#3c42ed',
          700: '#3232d2',
          800: '#2b2baa',
          900: '#292b87',
          950: '#1a1b52',
        },
      },
      borderRadius: {
        wp: '3px',
        'wp-lg': '4px',
      },
    },
  },
  plugins: [],
} satisfies Config
