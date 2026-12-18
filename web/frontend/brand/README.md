# The Helix logo

The logo is a mark of two strands that cross twice and narrow toward the steady state. The same shape is used at every size.

## The files

| File | Use |
|---|---|
| `public/logo/helix-mark.svg` | The mark on light grounds, at 48 px and larger |
| `public/logo/helix-mark-dark.svg` | The mark on dark grounds (`#23201c`), at 48 px and larger |
| `public/logo/helix-favicon.svg` | The mark on light grounds below 48 px: the same shape with a heavier stroke |
| `public/logo/helix-favicon-dark.svg` | The same, for dark grounds |

The colors are ink `#23201c` and oxblood `#8c2f28`; on dark grounds, `#f3eee4` and `#d9786d`. The mark is not recolored, rotated, stretched, outlined, or given a shadow. The space left clear around it is at least a quarter of its width.

## Where it is used

- The top bar of every page, the workspace included: the small mark at 28 px, left of the word "Helix", the two together one link to the landing page.
- The icon of a browser tab (`public/favicon.svg`, and `public/favicon.ico` at 16, 32, and 48 px), and the icon of a phone's home screen (`public/apple-touch-icon.png`).
- The card shown when a link to the site is shared (`public/og-card.png`, 1200 × 630).
- The first screen of the workspace, above its heading.
- The README of the repository, and the repository's picture and preview on GitHub (`brand/github-avatar-500.png` and `brand/github-social-preview-1280x640.png`, uploaded in the settings of the repository).

It is not used in the footer, in a tutorial, in a Reference page, or in a figure.

## Making the images again

The PNG and ICO files are made from the SVG files by `brand/make_assets.mjs`, with the headless Chromium of the browser tests:

```
cd web/frontend
node brand/make_assets.mjs
```
