import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { CSL } from "citeproc-plus";

const require = createRequire(import.meta.url);
const Citeproc = require("citeproc");

/// Styles listed first in the style manager. IDs must exist in the citeproc-plus bundle.
export const popularStyles = [
    "apa",
    "chicago-notes-bibliography",
    "chicago-shortened-notes-bibliography",
    "chicago-author-date",
    "modern-language-association",
    "harvard-cite-them-right",
    "ieee",
    "nlm-citation-sequence",
    "american-medical-association",
    "american-chemical-society",
    "nature"
];

/// Style names written by earlier versions of Brantly Cite, mapped to their CSL equivalents.
export const legacyStyleIDs = {
    "APA 7": "apa",
    "Chicago 17 (bibliography)": "chicago-notes-bibliography-17th-edition",
    "MLA 9": "modern-language-association",
    "Harvard (Cite Them Right)": "harvard-cite-them-right",
    "IEEE": "ieee",
    "Vancouver": "nlm-citation-sequence"
};

export class CSLCatalog {
    constructor(userStyleDirectory) {
        this.userStyleDirectory = userStyleDirectory;
        this.csl = new CSL();
        fs.mkdirSync(userStyleDirectory, { recursive: true });
    }

    async listStyles() {
        const bundled = await this.csl.getStyles();
        const styles = Object.entries(bundled).map(([id, title]) => ({ id, title, imported: false }));
        for (const style of this.importedStyles()) {
            styles.push({ id: style.id, title: style.title, imported: true });
        }
        return styles.sort((a, b) => {
            const ai = popularStyles.indexOf(a.id);
            const bi = popularStyles.indexOf(b.id);
            if (ai >= 0 || bi >= 0) return (ai < 0 ? Infinity : ai) - (bi < 0 ? Infinity : bi);
            return a.title.localeCompare(b.title);
        }).map((style) => ({ ...style, popular: popularStyles.includes(style.id) }));
    }

    /// Resolves a style ID to an independent CSL node. Unknown IDs are rejected because
    /// citeproc-plus otherwise falls back silently to an unrelated style.
    async loadStyle(requestedID) {
        const id = legacyStyleIDs[requestedID] ?? requestedID;
        const imported = this.importedStyles().find((style) => style.id === id);
        if (imported) {
            const parentID = dependentParentID(imported.node);
            const node = parentID ? await this.loadBundled(parentID) : imported.node;
            return { id, title: imported.title, node, imported: true };
        }
        const node = await this.loadBundled(id);
        return { id, title: (await this.csl.getStyles())[id], node, imported: false };
    }

    async loadBundled(id) {
        const bundled = await this.csl.getStyles();
        if (!(id in bundled)) throw new Error(`The citation style “${id}” is not available.`);
        return this.csl.getStyle(id);
    }

    async styleInfo(id) {
        const style = await this.loadStyle(id);
        return { id: style.id, title: style.title, mode: styleMode(style.node), imported: style.imported };
    }

    /// Validates and stores a user-supplied .csl file. Dependent styles are accepted when
    /// their parent is bundled, because most journal styles are distributed that way.
    async importStyle(xml) {
        let node;
        try {
            node = Citeproc.parseXml(String(xml));
        } catch {
            throw new Error("The file is not a readable CSL style.");
        }
        if (node?.name !== "style" || node.attrs?.xmlns !== "http://purl.org/net/xbiblio/csl") {
            throw new Error("Choose a CSL style file (.csl).");
        }
        const parentID = dependentParentID(node);
        if (parentID) {
            await this.loadBundled(parentID).catch(() => {
                throw new Error(`This dependent style requires “${parentID}”, which is not bundled.`);
            });
        } else if (!findNode(node, "citation")) {
            throw new Error("The style has no citation layout.");
        }
        const title = nodeText(findNode(node, "title")) || "Imported CSL style";
        const declaredID = nodeText(findNode(node, "id")) || title;
        const id = `user-${slug(declaredID).slice(0, 90) || Date.now()}`;
        fs.writeFileSync(path.join(this.userStyleDirectory, `${id}.csl`), String(xml), "utf8");
        return this.styleInfo(id);
    }

    importedStyles() {
        return fs.readdirSync(this.userStyleDirectory).filter((name) => name.endsWith(".csl")).flatMap((name) => {
            try {
                const node = Citeproc.parseXml(fs.readFileSync(path.join(this.userStyleDirectory, name), "utf8"));
                const id = path.basename(name, ".csl");
                return [{ id, title: nodeText(findNode(node, "title")) || id, node }];
            } catch {
                return [];
            }
        });
    }

    async makeEngine(styleNode, items) {
        const locale = await this.csl.getLocale(styleNode, "en-US");
        const sys = {
            retrieveItem: (id) => items[String(id).toLowerCase()],
            retrieveLocale: () => locale
        };
        return new Citeproc.Engine(sys, styleNode, "en-US");
    }

    /// Renders every citation in document order so the processor can choose first, subsequent,
    /// and ibid. forms, and renders the bibliography from the same processor state.
    ///
    /// Each cluster: { citationID, sourceIDs, locator?, noteIndex }. noteIndex is the footnote
    /// number for note styles and 0 for citations in the main text.
    async renderDocument({ style: styleID, clusters, items: suppliedItems }) {
        if (!clusters?.length) throw new Error("No citations were supplied.");
        const style = await this.loadStyle(styleID);
        const items = {};
        for (const item of suppliedItems) {
            const id = String(item.id).toLowerCase();
            items[id] = { ...item, id };
        }
        const engine = await this.makeEngine(style.node, items);
        const rendered = new Map();
        const preceding = [];
        for (const [index, cluster] of clusters.entries()) {
            const citationID = String(cluster.citationID ?? `brantly-${index}`);
            const noteIndex = Number(cluster.noteIndex) || 0;
            const citationItems = (cluster.sourceIDs ?? []).map((sourceID) => {
                const id = String(sourceID).toLowerCase();
                if (!items[id]) throw new Error("One or more Brantly library records are unavailable.");
                const locator = String(cluster.locator ?? "").trim();
                return locator ? { id, locator, label: "page" } : { id };
            });
            const [, updates] = engine.processCitationCluster(
                { citationID, citationItems, properties: { noteIndex } }, preceding, []
            );
            // A new citation can change earlier ones (disambiguation, ibid., renumbering).
            for (const [, html, updatedID] of updates) rendered.set(updatedID, html);
            preceding.push([citationID, noteIndex]);
        }
        return {
            style: { id: style.id, title: style.title, mode: styleMode(style.node), imported: style.imported },
            citations: clusters.map((cluster, index) => {
                const citationID = String(cluster.citationID ?? `brantly-${index}`);
                const html = rendered.get(citationID) ?? "";
                return { citationID, html, text: htmlText(html) };
            }),
            bibliography: renderBibliography(engine)
        };
    }
}

/// Classifies a style as "note" (footnotes), "numeric" ([1]-style), or "inline" (author-date).
export function styleMode(node) {
    if (node?.attrs?.class === "note") return "note";
    const citation = findNode(node, "citation");
    const macros = new Map((node?.children ?? [])
        .filter((child) => child?.name === "macro")
        .map((macro) => [macro.attrs?.name, macro]));
    const usesNumber = (current, seen = new Set()) => {
        if (!current || typeof current !== "object") return false;
        if (current.attrs?.variable?.split(" ").includes("citation-number")) return true;
        const macroName = current.attrs?.macro;
        if (macroName && !seen.has(macroName)) {
            seen.add(macroName);
            if (usesNumber(macros.get(macroName), seen)) return true;
        }
        return (current.children ?? []).some((child) => usesNumber(child, seen));
    };
    return usesNumber(citation) ? "numeric" : "inline";
}

function dependentParentID(node) {
    const info = findNode(node, "info");
    const link = (info?.children ?? []).find((child) => child?.name === "link" && child.attrs?.rel === "independent-parent");
    const href = link?.attrs?.href;
    return href ? href.replace(/\/+$/, "").split("/").pop() : null;
}

function findNode(node, name) {
    if (!node || typeof node !== "object") return null;
    if (node.name === name) return node;
    for (const child of node.children ?? []) {
        const found = findNode(child, name);
        if (found) return found;
    }
    return null;
}

function nodeText(node) {
    return (node?.children ?? []).filter((child) => typeof child === "string").join("").trim();
}

function slug(value) {
    return String(value).toLowerCase().replace(/^https?:\/\//, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
}

export function htmlText(html) {
    return String(html).replace(/<br\s*\/?>/gi, "\n").replace(/<[^>]+>/g, "")
        .replace(/&nbsp;/g, " ").replace(/&#38;/g, "&").replace(/&amp;/g, "&")
        .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, "\"").replace(/&#39;/g, "'");
}

function renderBibliography(engine) {
    const result = engine.makeBibliography();
    if (!result) return { html: "", text: "", entries: [], hangingIndent: false };
    const [parameters, entries] = result;
    const hanging = parameters.hangingindent ? "margin-left:36pt;text-indent:-36pt;" : "";
    // Numeric styles split the number and text into blocks; Word needs one paragraph per entry.
    const contents = entries.map((entry) => entry.trim()
        .replace(/<div class="csl-left-margin">([\s\S]*?)<\/div>\s*/g, "$1 ")
        .replace(/<div class="csl-right-inline">([\s\S]*?)<\/div>/g, "$1")
        .replace(/^<div class="csl-entry">|<\/div>$/g, "")
        .trim());
    const html = contents.map((content) => `<p style="margin:0 0 12pt 0;${hanging}">${content}</p>`).join("");
    return {
        html,
        text: contents.map((content) => htmlText(content).trim()).join("\n\n"),
        entries: contents,
        hangingIndent: Boolean(parameters.hangingindent)
    };
}
