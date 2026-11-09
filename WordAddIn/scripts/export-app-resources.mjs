// Developer tool: exports the citation engine and bundled CSL data into the app's resources.
// Run with `npm run export-app-resources` after updating citeproc or citeproc-plus.
//
// Output (in "Brantly Digital Library/BrantlyCite"):
//   citeproc.js           citeproc-js, evaluated by JavaScriptCore in the app
//   CSLStyleIndex.json    [{ id, title, mode, locale, popular, offset, length }]
//   CSLStyles.bin         each style's CSL-JSON, raw-DEFLATE compressed, at offset/length
//   CSLLocales.json       { "en-US": <locale CSL-JSON>, ... }

import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";
import { CSL } from "citeproc-plus";
import { popularStyles, styleMode } from "../csl-engine.mjs";

const require = createRequire(import.meta.url);
const addInDirectory = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const output = path.join(addInDirectory, "..", "Brantly Digital Library", "BrantlyCite");
fs.mkdirSync(output, { recursive: true });

const csl = new CSL();
const titles = await csl.getStyles();
const index = [];
const blobs = [];
const localeStyles = new Map();
let offset = 0;

for (const [id, title] of Object.entries(titles)) {
    const node = await csl.getStyle(id);
    const blob = zlib.deflateRawSync(Buffer.from(JSON.stringify(node)), { level: 9 });
    const locale = node.attrs?.["default-locale"] ?? "en-US";
    if (!localeStyles.has(locale)) localeStyles.set(locale, node);
    index.push({ id, title, mode: styleMode(node), locale, popular: popularStyles.includes(id), offset, length: blob.length });
    blobs.push(blob);
    offset += blob.length;
}

const locales = {};
localeStyles.set("en-US", localeStyles.get("en-US") ?? { attrs: {} });
for (const [code, node] of localeStyles) {
    locales[code] = await csl.getLocale(node, "en-US");
}

// The app lists styles in index order: popular styles first, then alphabetically.
index.sort((a, b) => {
    const ai = popularStyles.indexOf(a.id);
    const bi = popularStyles.indexOf(b.id);
    if (ai >= 0 || bi >= 0) return (ai < 0 ? Infinity : ai) - (bi < 0 ? Infinity : bi);
    return a.title.localeCompare(b.title);
});

fs.writeFileSync(path.join(output, "CSLStyles.bin"), Buffer.concat(blobs));
fs.writeFileSync(path.join(output, "CSLStyleIndex.json"), JSON.stringify(index));
fs.writeFileSync(path.join(output, "CSLLocales.json"), JSON.stringify(locales));
fs.copyFileSync(require.resolve("citeproc/citeproc_commonjs.js"), path.join(output, "citeproc.js"));

const size = (name) => `${(fs.statSync(path.join(output, name)).size / 1_000_000).toFixed(1)} MB`;
console.log(`Exported ${index.length} styles (${size("CSLStyles.bin")}) and ${Object.keys(locales).length} locales (${size("CSLLocales.json")}) to ${output}`);

// Notices and style credits must always match the bundled data.
await import("./export-notices.mjs");
