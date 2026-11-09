// Word-independent helpers for managed citations. Kept free of Office.js so they can be unit tested.

export const tagPrefix = "brantly-citation:";
export const tagVersion = 2;

/// Encodes citation metadata into the compact, URL-safe tag stored on a Word content control.
/// Matches WordCitationPayload.contentControlTag in the native app.
export function encodeTag({ kind = "citation", sourceIDs, style, locator }) {
    const payload = { version: tagVersion, kind, sourceIDs, style };
    const cleaned = String(locator ?? "").trim();
    if (cleaned) payload.locator = cleaned;
    const bytes = new TextEncoder().encode(JSON.stringify(payload));
    let binary = "";
    for (const byte of bytes) binary += String.fromCharCode(byte);
    return tagPrefix + btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function decodeTag(tag) {
    if (typeof tag !== "string" || !tag.startsWith(tagPrefix)) return null;
    try {
        let encoded = tag.slice(tagPrefix.length).replace(/-/g, "+").replace(/_/g, "/");
        encoded += "=".repeat((4 - encoded.length % 4) % 4);
        const binary = atob(encoded);
        const bytes = Uint8Array.from(binary, (character) => character.charCodeAt(0));
        const payload = JSON.parse(new TextDecoder().decode(bytes));
        if (!Array.isArray(payload.sourceIDs) || typeof payload.style !== "string") return null;
        return {
            version: payload.version,
            kind: payload.kind === "bibliography" ? "bibliography" : "citation",
            sourceIDs: payload.sourceIDs,
            style: payload.style,
            locator: payload.locator ?? ""
        };
    } catch {
        return null;
    }
}

const entities = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " " };

function decodeEntities(text) {
    return text.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (match, name) => {
        if (name[0] === "#") {
            const code = name[1].toLowerCase() === "x" ? parseInt(name.slice(2), 16) : parseInt(name.slice(1), 10);
            return Number.isFinite(code) ? String.fromCodePoint(code) : match;
        }
        return entities[name.toLowerCase()] ?? match;
    });
}

/// Splits citeproc-js HTML into plain-text runs with the formatting Word needs to reapply.
/// Writing text and formatting separately keeps the document's own font and size.
export function htmlRuns(html) {
    const runs = [];
    const stack = [{ italic: false, bold: false, superscript: false, tag: null }];
    const tokens = String(html).match(/<[^>]+>|[^<]+/g) ?? [];
    for (const token of tokens) {
        const current = stack[stack.length - 1];
        if (!token.startsWith("<")) {
            push(runs, decodeEntities(token), current);
            continue;
        }
        const closing = token.match(/^<\/\s*([a-z0-9]+)/i);
        if (closing) {
            const name = closing[1].toLowerCase();
            const index = stack.map((entry) => entry.tag).lastIndexOf(name);
            if (index > 0) stack.length = index;
            continue;
        }
        const opening = token.match(/^<\s*([a-z0-9]+)/i);
        if (!opening) continue;
        const name = opening[1].toLowerCase();
        if (name === "br") {
            push(runs, "\n", current);
            continue;
        }
        const style = (token.match(/style\s*=\s*["']([^"']*)/i)?.[1] ?? "").toLowerCase();
        const next = { ...current, tag: name };
        if (name === "i" || name === "em") next.italic = true;
        if (name === "b" || name === "strong") next.bold = true;
        if (name === "sup") next.superscript = true;
        if (/font-style:\s*italic/.test(style)) next.italic = true;
        if (/font-style:\s*normal/.test(style)) next.italic = false;
        if (/font-weight:\s*bold/.test(style)) next.bold = true;
        if (/font-weight:\s*normal/.test(style)) next.bold = false;
        if (/vertical-align:\s*super/.test(style)) next.superscript = true;
        if (!token.endsWith("/>")) stack.push(next);
    }
    return runs;
}

function push(runs, text, format) {
    if (!text) return;
    const last = runs[runs.length - 1];
    if (last && last.italic === format.italic && last.bold === format.bold && last.superscript === format.superscript) {
        last.text += text;
    } else {
        runs.push({ text, italic: format.italic, bold: format.bold, superscript: format.superscript });
    }
}

/// For each formatted run, the text Word should search for and which match to format.
/// Word's search returns non-overlapping matches left to right, so earlier occurrences are counted.
export function formattingTargets(runs) {
    const plain = runs.map((run) => run.text).join("");
    const targets = [];
    let offset = 0;
    for (const run of runs) {
        const searchText = run.text.trim();
        if ((run.italic || run.bold || run.superscript) && searchText && searchText.length <= 255) {
            const start = offset + run.text.indexOf(searchText);
            targets.push({
                searchText,
                occurrence: countOccurrences(plain.slice(0, start), searchText),
                italic: run.italic, bold: run.bold, superscript: run.superscript
            });
        }
        offset += run.text.length;
    }
    return { plain, targets };
}

function countOccurrences(text, value) {
    let count = 0;
    for (let index = text.indexOf(value); index >= 0; index = text.indexOf(value, index + value.length)) count += 1;
    return count;
}

/// Word search treats ^ as a special-character prefix.
export function escapeSearchText(text) {
    return text.replace(/\^/g, "^^");
}

/// Interleaves citations in the main text with citations inside footnotes.
/// `inline` is in document order. `notes` is in footnote order; each note lists its citations and
/// `inlineBefore`, the number of inline citations that precede its reference mark.
export function orderCitations(inline, notes) {
    const ordered = [];
    let next = 0;
    for (const [index, note] of notes.entries()) {
        while (next < Math.min(note.inlineBefore, inline.length)) ordered.push({ ...inline[next++], noteIndex: 0 });
        for (const citation of note.citations) ordered.push({ ...citation, noteIndex: index + 1 });
    }
    while (next < inline.length) ordered.push({ ...inline[next++], noteIndex: 0 });
    return ordered;
}

export function modeLabel(mode) {
    return mode === "note" ? "Footnotes" : mode === "numeric" ? "Numbered" : "Author–date";
}
