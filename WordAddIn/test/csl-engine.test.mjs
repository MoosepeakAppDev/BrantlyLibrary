import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { CSLCatalog } from "../csl-engine.mjs";

const book = {
    id: "8F3C1D2E-0000-4000-8000-000000000001",
    type: "book",
    title: "The Shape of Networks",
    author: [{ family: "Rivera", given: "Ana" }],
    publisher: "Harbor Press",
    "publisher-place": "Boston",
    issued: { "date-parts": [[2021]] }
};
const article = {
    id: "8F3C1D2E-0000-4000-8000-000000000002",
    type: "article-journal",
    title: "Cyber Deterrence Revisited",
    author: [{ family: "Okafor", given: "Chidi" }],
    "container-title": "Journal of Strategic Studies",
    volume: "44",
    issue: "2",
    page: "101-130",
    issued: { "date-parts": [[2020, 3]] }
};

function makeCatalog() {
    return new CSLCatalog(fs.mkdtempSync(path.join(os.tmpdir(), "brantly-csl-")));
}

test("styles are classified as note, numeric, or inline", async () => {
    const catalog = makeCatalog();
    assert.equal((await catalog.styleInfo("chicago-notes-bibliography")).mode, "note");
    assert.equal((await catalog.styleInfo("ieee")).mode, "numeric");
    assert.equal((await catalog.styleInfo("nlm-citation-sequence")).mode, "numeric");
    assert.equal((await catalog.styleInfo("apa")).mode, "inline");
});

test("unknown style IDs are rejected instead of falling back", async () => {
    await assert.rejects(makeCatalog().styleInfo("vancouver"), /not available/);
});

test("legacy Brantly style names resolve to CSL styles", async () => {
    assert.equal((await makeCatalog().styleInfo("APA 7")).id, "apa");
});

test("popular styles are listed first and all exist", async () => {
    const styles = await makeCatalog().listStyles();
    assert.equal(styles[0].id, "apa");
    assert.ok(styles.length > 1000);
    assert.ok(styles.filter((style) => style.popular).length >= 10);
});

test("Chicago notes use a full first note and a shortened later note", async () => {
    const result = await makeCatalog().renderDocument({
        style: "chicago-notes-bibliography",
        items: [book, article],
        clusters: [
            { citationID: "a", sourceIDs: [book.id], locator: "12", noteIndex: 1 },
            { citationID: "b", sourceIDs: [article.id], noteIndex: 2 },
            { citationID: "c", sourceIDs: [book.id], locator: "40", noteIndex: 3 }
        ]
    });
    const [first, , later] = result.citations.map((citation) => citation.text);
    assert.equal(first, "Ana Rivera, The Shape of Networks (Harbor Press, 2021), 12.");
    assert.match(later, /Rivera, .*Shape of Networks.*, 40/);
    assert.doesNotMatch(later, /Harbor Press/);
    assert.equal(result.style.mode, "note");
    assert.match(result.bibliography.text, /Okafor, Chidi\./);
    assert.match(result.bibliography.html, /<i>The Shape of Networks<\/i>/);
});

test("numeric styles number sources in citation order", async () => {
    const result = await makeCatalog().renderDocument({
        style: "ieee",
        items: [book, article],
        clusters: [
            { citationID: "a", sourceIDs: [article.id], noteIndex: 0 },
            { citationID: "b", sourceIDs: [book.id], noteIndex: 0 }
        ]
    });
    assert.deepEqual(result.citations.map((citation) => citation.text), ["[1]", "[2]"]);
    assert.match(result.bibliography.text, /^\[1\] C\. Okafor/);
    assert.doesNotMatch(result.bibliography.html, /csl-left-margin/);
});

test("imported dependent styles resolve through their bundled parent", async () => {
    const catalog = makeCatalog();
    const info = await catalog.importStyle(`<?xml version="1.0" encoding="utf-8"?>
<style xmlns="http://purl.org/net/xbiblio/csl" class="in-text" version="1.0">
  <info>
    <title>Example Journal of Security</title>
    <id>http://www.zotero.org/styles/example-journal-of-security</id>
    <link href="http://www.zotero.org/styles/example-journal-of-security" rel="self"/>
    <link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>
  </info>
</style>`);
    assert.equal(info.title, "Example Journal of Security");
    assert.equal(info.imported, true);
    assert.equal(info.mode, "inline");
    const result = await catalog.renderDocument({
        style: info.id, items: [book], clusters: [{ sourceIDs: [book.id], noteIndex: 0 }]
    });
    assert.equal(result.citations[0].text, "(Rivera, 2021)");
});

test("non-CSL files are rejected on import", async () => {
    await assert.rejects(makeCatalog().importStyle("<html></html>"), /CSL style/);
});
