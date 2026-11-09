// Developer tool: writes the third-party notices bundled with the app.
// Run with `npm run export-notices` (also run by `npm run export-app-resources`).
//
// Output (in "Brantly Digital Library/BrantlyCite"):
//   ThirdPartyNotices.txt       citeproc-js (CPAL-1.0), CSL styles and locales (CC BY-SA 3.0)
//   CitationStyleCredits.txt    authors, contributors, and rights of every bundled style
//
// citeproc-plus removes each style's <info> block, so credits are read from the CSL styles
// repository at the exact commit citeproc-plus bundled (styles_version.txt).

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const Citeproc = require("citeproc");
const addInDirectory = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const output = path.join(addInDirectory, "..", "Brantly Digital Library", "BrantlyCite");
const licenses = path.join(addInDirectory, "licenses");
// citeproc-plus does not export its package files, so read them from node_modules directly.
const modules = path.join(addInDirectory, "node_modules");
const plusDirectory = path.join(modules, "citeproc-plus");
const read = (file) => fs.readFileSync(file, "utf8");
const version = (name) => JSON.parse(read(path.join(modules, name, "package.json"))).version;

const stylesCommit = read(path.join(plusDirectory, "styles_version.txt")).trim();
const localesCommit = read(path.join(plusDirectory, "locales_version.txt")).trim();
const index = JSON.parse(read(path.join(output, "CSLStyleIndex.json")));

// MARK: Style credits

const workDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "brantly-csl-styles-"));
const archive = path.join(workDirectory, "styles.tar.gz");
const response = await fetch(`https://codeload.github.com/citation-style-language/styles/tar.gz/${stylesCommit}`);
if (!response.ok) throw new Error(`Could not download the CSL styles repository (${response.status}).`);
fs.writeFileSync(archive, Buffer.from(await response.arrayBuffer()));
execFileSync("/usr/bin/tar", ["-xzf", archive, "-C", workDirectory]);
const repository = path.join(workDirectory, `styles-${stylesCommit}`);

const children = (node, name) => (node?.children ?? []).filter((child) => child?.name === name);
const text = (node) => (node?.children ?? []).filter((child) => typeof child === "string").join("").trim();
const names = (info, role) => children(info, role).map((person) => text(children(person, "name")[0])).filter(Boolean);

const credits = [];
const missing = [];
const licenseCounts = {};
for (const style of [...index].sort((a, b) => a.title.localeCompare(b.title))) {
    const file = path.join(repository, `${style.id}.csl`);
    if (!fs.existsSync(file)) {
        missing.push(style.id);
        continue;
    }
    const info = children(Citeproc.parseXml(read(file)), "info")[0];
    const rights = children(info, "rights")[0];
    const license = rights?.attrs?.license ?? "";
    licenseCounts[license || "(none stated)"] = (licenseCounts[license || "(none stated)"] ?? 0) + 1;
    const authors = names(info, "author");
    const contributors = names(info, "contributor");
    const source = children(info, "link").find((link) => link.attrs?.rel === "self")?.attrs?.href ?? text(children(info, "id")[0]);
    credits.push([
        `${style.title} (${style.id})`,
        authors.length ? `  Authors: ${authors.join(", ")}` : null,
        contributors.length ? `  Contributors: ${contributors.join(", ")}` : null,
        `  Rights: ${text(rights) || "Not stated"}${license ? ` (${license})` : ""}`,
        `  Source: ${source}`
    ].filter(Boolean).join("\n"));
}
fs.rmSync(workDirectory, { recursive: true, force: true });
if (missing.length) throw new Error(`No source found for ${missing.length} bundled styles: ${missing.slice(0, 5).join(", ")}…`);

fs.writeFileSync(path.join(output, "CitationStyleCredits.txt"), `CITATION STYLE CREDITS

Brantly Cite includes ${credits.length} citation styles from the Citation Style Language project
(https://github.com/citation-style-language/styles, commit ${stylesCommit}).

Each style is licensed by its authors under the terms shown with it, normally the Creative Commons
Attribution-ShareAlike 3.0 License (https://creativecommons.org/licenses/by-sa/3.0/). The styles
were converted from CSL XML to JSON for use in this app; the converted files omit each style's
<info> section, which is reproduced below. The converted styles are distributed under the same
license as the originals.

${credits.join("\n\n")}
`);

// MARK: Notices

const rule = "=".repeat(78);
const citeprocHeader = read(require.resolve("citeproc/citeproc_commonjs.js")).match(/^\/\*([\s\S]*?)\*\//)[1]
    .split("\n").map((line) => line.replace(/^\s+/, "")).join("\n").trim();

fs.writeFileSync(path.join(output, "ThirdPartyNotices.txt"), `THIRD-PARTY NOTICES

Brantly Digital Library includes the following third-party software and data in its
Brantly Cite citation engine. Their licenses apply only to those components.

  1. citeproc-js ${version("citeproc")} — Common Public Attribution License 1.0
  2. Citation Style Language styles — Creative Commons Attribution-ShareAlike 3.0
  3. Citation Style Language locales — Creative Commons Attribution-ShareAlike 3.0

${rule}
1. citeproc-js
${rule}

citeproc-js formats citations and bibliographies.
https://github.com/Juris-M/citeproc-js

${citeprocHeader}

citeproc-js is offered under either the CPAL or the AGPL. Brantly Digital Library uses it under
the Common Public Attribution License, Version 1.0, reproduced below. citeproc-js is included
unmodified; its complete source code is the file citeproc.js inside the application bundle
(Contents/Resources) and is also available from the URL above. Software in Brantly Digital
Library other than citeproc-js is not Covered Code under the CPAL.

${read(path.join(licenses, "CPAL-1.0.txt")).trim()}

${rule}
2. Citation Style Language styles
${rule}

${credits.length} citation styles from https://github.com/citation-style-language/styles
(commit ${stylesCommit}), licensed by their authors under the Creative Commons
Attribution-ShareAlike 3.0 License. The styles were converted from CSL XML to JSON. The authors,
contributors, and rights statement of each style are listed in "Citation Style Credits", available
from the same Acknowledgements window (CitationStyleCredits.txt in the application bundle).

Licenses stated by the bundled styles: ${Object.entries(licenseCounts).map(([license, count]) => `${license} (${count})`).join("; ")}.

Styles you import into Brantly Cite remain under their own licenses.

${rule}
3. Citation Style Language locales
${rule}

Localized terms from https://github.com/citation-style-language/locales (commit ${localesCommit}),
licensed under the Creative Commons Attribution-ShareAlike 3.0 License. The locales were converted
from CSL XML to JSON; their translators and rights are listed below.

${read(path.join(licenses, "CSL-locale-credits.txt")).trim()}

${rule}
Creative Commons Attribution-ShareAlike 3.0 Unported
${rule}

${read(path.join(licenses, "CC-BY-SA-3.0.txt")).trim()}
`);

const size = (name) => `${(fs.statSync(path.join(output, name)).size / 1000).toFixed(0)} KB`;
console.log(`Wrote ThirdPartyNotices.txt (${size("ThirdPartyNotices.txt")}) and credits for ${credits.length} styles (${size("CitationStyleCredits.txt")}).`);
console.log("Style licenses:", licenseCounts);
