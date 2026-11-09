import assert from "node:assert/strict";
import test from "node:test";
import {
    decodeTag, encodeTag, escapeSearchText, formattingTargets, htmlRuns, orderCitations
} from "../../Brantly Digital Library/BrantlyCite/citation-document.js";

const sourceID = "8F3C1D2E-0000-4000-8000-000000000001";

test("tags round-trip, including non-ASCII locators", () => {
    const tag = encodeTag({ sourceIDs: [sourceID], style: "chicago-notes-bibliography", locator: " 12–14 " });
    assert.match(tag, /^brantly-citation:[A-Za-z0-9_-]+$/);
    assert.deepEqual(decodeTag(tag), {
        version: 2, kind: "citation", sourceIDs: [sourceID], style: "chicago-notes-bibliography", locator: "12–14"
    });
});

test("tags written by the native app decode", () => {
    // WordCitationPayload.contentControlTag for one source, APA 7, page 42.
    const json = JSON.stringify({ version: 1, kind: "citation", sourceIDs: [sourceID], style: "APA 7", locator: "42" });
    const tag = "brantly-citation:" + Buffer.from(json).toString("base64url");
    assert.equal(decodeTag(tag).style, "APA 7");
    assert.equal(decodeTag(tag).locator, "42");
    assert.equal(decodeTag("brantly-citation:@@@"), null);
    assert.equal(decodeTag("other"), null);
});

test("citeproc HTML becomes formatted runs", () => {
    const runs = htmlRuns("Ana Rivera, <i>The Shape &amp; Form <span style=\"font-style:normal;\">of</span> Networks</i> (Harbor, 2021), 12.");
    assert.deepEqual(runs.map((run) => [run.text, run.italic]), [
        ["Ana Rivera, ", false],
        ["The Shape & Form ", true],
        ["of", false],
        [" Networks", true],
        [" (Harbor, 2021), 12.", false]
    ]);
    assert.deepEqual(htmlRuns("<sup>1</sup>&#8220;Title&#8221;").map((run) => [run.text, run.superscript]),
        [["1", true], ["“Title”", false]]);
});

test("formatting targets count earlier matches of the same text", () => {
    const { plain, targets } = formattingTargets(htmlRuns("Networks, in <i>Networks</i>."));
    assert.equal(plain, "Networks, in Networks.");
    assert.deepEqual(targets, [{ searchText: "Networks", occurrence: 1, italic: true, bold: false, superscript: false }]);
    assert.equal(escapeSearchText("a^b"), "a^^b");
});

test("main-text and footnote citations are interleaved in document order", () => {
    const ordered = orderCitations(
        [{ citationID: "i1" }, { citationID: "i2" }, { citationID: "i3" }],
        [
            { inlineBefore: 1, citations: [{ citationID: "n1a" }, { citationID: "n1b" }] },
            { inlineBefore: 1, citations: [{ citationID: "n2" }] },
            { inlineBefore: 3, citations: [{ citationID: "n3" }] }
        ]
    );
    assert.deepEqual(ordered.map((entry) => [entry.citationID, entry.noteIndex]), [
        ["i1", 0], ["n1a", 1], ["n1b", 1], ["n2", 2], ["i2", 0], ["i3", 0], ["n3", 3]
    ]);
});
