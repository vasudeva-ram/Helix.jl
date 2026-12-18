# Third-party software in the built website

The website that Helix serves is built from the code in `web/frontend` and from
the open-source packages below. Each package stays under its own license, and
the built files carry them. The list is made from
`web/frontend/package-lock.json`; packages used only to build or to test the
website are not in the built files and are not listed.

| Package | License |
|---|---|
| `@babel/runtime` | MIT |
| `@codemirror/autocomplete` | MIT |
| `@codemirror/commands` | MIT |
| `@codemirror/lang-yaml` | MIT |
| `@codemirror/language` | MIT |
| `@codemirror/lint` | MIT |
| `@codemirror/search` | MIT |
| `@codemirror/state` | MIT |
| `@codemirror/theme-one-dark` | MIT |
| `@codemirror/view` | MIT |
| `@lezer/common` | MIT |
| `@lezer/highlight` | MIT |
| `@lezer/lr` | MIT |
| `@lezer/yaml` | MIT |
| `@marijn/find-cluster-break` | MIT |
| `@remix-run/router` | MIT |
| `@uiw/codemirror-extensions-basic-setup` | MIT |
| `@uiw/react-codemirror` | MIT |
| `argparse` | PSF-2.0, Python-2.0 |
| `codemirror` | MIT |
| `commander` | MIT |
| `crelt` | MIT |
| `entities` | BSD-2-Clause |
| `github-slugger` | ISC |
| `js-tokens` | MIT |
| `js-yaml` | MIT |
| `katex` | MIT |
| `linkify-it` | MIT |
| `loose-envify` | MIT |
| `markdown-it` | MIT |
| `mdurl` | MIT |
| `object-assign` | MIT |
| `prop-types` | MIT |
| `punycode.js` | MIT |
| `react` | MIT |
| `react-dom` | MIT |
| `react-is` | MIT |
| `react-katex` | MIT |
| `react-router` | MIT |
| `react-router-dom` | MIT |
| `scheduler` | MIT |
| `style-mod` | MIT |
| `uc.micro` | MIT |
| `w3c-keyname` | MIT |

## Fonts

The website carries the font files of four typefaces, so that a page asks no
other server for them: Spectral (Copyright 2017 The Spectral Project Authors),
IBM Plex Mono (Copyright 2017 IBM Corp.), Public Sans (Copyright 2015 The
Public Sans Project Authors), and Literata (Copyright 2017 The Literata
Project Authors). All four are under the SIL Open Font License 1.1; the text
is in `LICENSES/OFL-1.1.txt`, and the built website serves a copy at
`/licenses/OFL-1.1.txt`. The font files are not part of this repository: the
build takes them from the npm packages `@fontsource/spectral`,
`@fontsource/ibm-plex-mono`, `@fontsource/public-sans`, and
`@fontsource/literata`. The math fonts come with `katex` (the table above;
the fonts of KaTeX are under the SIL Open Font License 1.1 as well).

## Julia packages

The Julia packages that Helix depends on are named in `Project.toml`. Julia's
package manager installs them separately, each under its own license (MIT,
BSD, Apache 2.0 or the Mozilla Public License 2.0). They are not part of this
repository.
