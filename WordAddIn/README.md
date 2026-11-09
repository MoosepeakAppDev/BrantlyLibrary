# Brantly Cite for Microsoft Word

Brantly Cite inserts managed citations, footnotes, and bibliographies from Brantly Digital Library into Word.

## How it runs

The Brantly Digital Library app does everything itself; Node is not needed to use the add-in.

- The app serves the task pane at `https://localhost:3000`, on the loopback interface only.
- It creates a self-signed certificate for localhost on each Mac and keeps its key in the login keychain.
- Citations and bibliographies are rendered with [citeproc-js](https://github.com/Juris-M/citeproc-js) in JavaScriptCore (`CitationEngine.swift`), using about 2,850 bundled CSL styles. Imported `.csl` files are stored in the app's Application Support folder.

The task pane files, manifest, and CSL data live in `Brantly Digital Library/BrantlyCite/` and are bundled into the app.

## Setting up Word

On first launch the app opens **Set Up Word Add-in** (also under the app menu):

1. **Trust Certificate** — macOS asks for your password once. If it can't, choose **Open in Keychain Access**, double-click "Brantly Cite localhost", and set Trust to Always Trust.
2. **Install in Word** — copies the manifest into Word's add-in folder as `brantly-cite.xml` and removes older copies of the same add-in. While the app is sandboxed, macOS asks you to choose that folder once.
3. Restart Word and choose **References ▸ Brantly Cite**.

The app offers setup again when an update changes the manifest.

## Citation styles

- **Style menu:** search every bundled style by name or ID. Popular styles are listed first.
- **Imported styles:** choose **Import CSL style…** to add a `.csl` file. Dependent journal styles are accepted when their parent style is bundled.
- **Style types:** each style is shown as *Footnotes*, *Numbered*, or *Author–date*.
- **One style per document:** the style is saved in the document, so first-note and later-note forms are tracked consistently.

With a note style such as Chicago notes and bibliography, **Insert citation** adds a real Word footnote. Every change re-renders all citations in document order: the first citation of a source is full; later ones use the style's shortened or ibid. form, and numbering and the bibliography stay in sync.

Switching to a note style moves in-text citations into footnotes. Switching back moves footnotes that contain only a citation into the text; footnotes with your own commentary stay. Check punctuation after switching.

Footnotes require Word API 1.5 (current Word for Mac).

## Development

This folder holds developer tooling only.

- `npm install`, then `npm run export-app-resources` regenerates `CSLStyleIndex.json`, `CSLStyles.bin`, `CSLLocales.json`, and `citeproc.js` in `BrantlyCite/` after updating `citeproc` or `citeproc-plus`.
- `npm test` runs the task pane helper tests and the reference CSL tests.
- `server.mjs` and `scripts/service.mjs` are the earlier Node server and are no longer used. Don't run them while the app is open, since both use port 3000.

## Licenses

| Component | License | How the app complies |
| --- | --- | --- |
| citeproc-js | CPAL 1.0 (chosen over the AGPL option) | Ships unmodified with its license header, as readable source in the app bundle; CPAL text in the notices. Its license has no Exhibit B, so no launch-screen attribution is required (CPAL §14(c)). |
| CSL styles (2,856) | CC BY-SA 3.0 | Authors, contributors, and rights of every style listed in Citation Style Credits; conversion to JSON noted; converted styles offered under the same license. |
| CSL locales | CC BY-SA 3.0 | Translators listed in the notices. |

The notices appear in **Help ▸ Acknowledgements**, with a summary in the About panel and the task pane footer.

- `licenses/` holds the CPAL-1.0 and CC BY-SA 3.0 texts (from SPDX) and the locale credits.
- `npm run export-notices` regenerates `ThirdPartyNotices.txt` and `CitationStyleCredits.txt`. It downloads the CSL styles repository at the commit citeproc-plus bundled, because citeproc-plus strips style credits. `npm run export-app-resources` runs it automatically.
- `ThirdPartyNoticesTests` fails the build's tests if a bundled style is missing from the credits.

citeproc-plus (LGPL) is used only by these developer scripts; none of its code ships in the app.
