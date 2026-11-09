import {
    decodeTag, encodeTag, escapeSearchText, formattingTargets, htmlRuns, modeLabel, orderCitations, tagPrefix
} from "./citation-document.js";

const citationTitle = "Brantly Citation";
const bibliographyTitle = "Brantly Bibliography";
const placeholder = "Brantly citation…";
const styleSettingKey = "brantlyCitationStyle";
const selectedSourceIDs = new Set();
let styles = [];
let documentStyle = null;
let searchTimer;

Office.onReady(async (info) => {
    const connection = document.querySelector("#connection");
    if (info.host !== Office.HostType.Word) {
        connection.textContent = "Open this add-in in Microsoft Word.";
        return;
    }
    document.querySelector("#search").addEventListener("input", scheduleSearch);
    document.querySelector("#style-search").addEventListener("input", renderStyleList);
    document.querySelector("#style-picker").addEventListener("toggle", (event) => {
        if (event.target.open) document.querySelector("#style-search").focus();
    });
    document.querySelector("#import-style").addEventListener("click", () => document.querySelector("#style-file").click());
    document.querySelector("#style-file").addEventListener("change", importStyleFile);
    document.querySelector("#insert-selected").addEventListener("click", insertSelectedSources);
    document.querySelector("#insert-latest").addEventListener("click", insertLatestCitation);
    document.querySelector("#edit-citation").addEventListener("click", updateSelectedCitation);
    document.querySelector("#refresh").addEventListener("click", () => refreshDocument("Updated every citation."));
    document.querySelector("#bibliography").addEventListener("click", () => refreshDocument("The bibliography is up to date.", { bibliography: true }));
    const automaticBibliography = document.querySelector("#automatic-bibliography");
    automaticBibliography.checked = localStorage.getItem("automaticBibliography") === "true";
    automaticBibliography.addEventListener("change", () => {
        localStorage.setItem("automaticBibliography", String(automaticBibliography.checked));
        if (automaticBibliography.checked) refreshDocument("The bibliography is up to date.", { bibliography: true });
    });
    await connect();
});

async function connect() {
    try {
        const status = await nativeJSON("/v1/status");
        document.querySelector("#connection").textContent = `Connected · ${status.libraryItems} library items`;
    } catch (error) {
        document.querySelector("#connection").textContent = "Library app not connected";
        setStatus(error.message, true);
    }
    try {
        styles = (await localJSON("/api/csl/styles")).styles;
        documentStyle = await localJSON(`/api/csl/styles/${encodeURIComponent(await initialStyleID())}`)
            .catch(() => localJSON("/api/csl/styles/apa"));
        showDocumentStyle();
        renderStyleList();
        await searchLibrary();
        await runInWord("Reading citations in the document", async (context) => updateCount((await collectCitations(context)).length));
    } catch (error) {
        setStatus(error.message, true);
    }
}

// MARK: Style manager

/// The document's saved style, else the style recorded on its first citation, else the last style used.
async function initialStyleID() {
    const saved = Office.context.document.settings.get(styleSettingKey);
    if (saved) return saved;
    let fromCitation = null;
    await runInWord("Reading the document's citation style", async (context) => {
        const citations = await collectCitations(context);
        fromCitation = citations[0]?.payload.style ?? null;
    });
    return fromCitation ?? localStorage.getItem(styleSettingKey) ?? "apa";
}

function showDocumentStyle() {
    document.querySelector("#current-style").textContent = documentStyle.title;
    document.querySelector("#current-mode").textContent = modeLabel(documentStyle.mode);
    document.querySelector("#insert-selected").textContent =
        documentStyle.mode === "note" ? "Insert footnote citation" : "Insert citation";
}

function renderStyleList() {
    const terms = document.querySelector("#style-search").value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    const matches = styles.filter((style) => terms.length
        ? terms.every((term) => style.title.toLowerCase().includes(term) || style.id.includes(term))
        : style.popular || style.imported);
    const list = document.querySelector("#style-list");
    list.replaceChildren();
    for (const style of matches.slice(0, 60)) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "style-option";
        button.setAttribute("aria-pressed", String(style.id === documentStyle?.id));
        const title = document.createElement("span");
        title.className = "result-title";
        title.textContent = style.title;
        const meta = document.createElement("span");
        meta.className = "result-meta";
        meta.textContent = style.imported ? "Imported" : style.id;
        button.append(title, meta);
        button.addEventListener("click", () => chooseStyle(style.id));
        list.append(button);
    }
    if (!matches.length) list.textContent = "No styles match.";
    else if (matches.length > 60) {
        const more = document.createElement("p");
        more.className = "help";
        more.textContent = `Showing 60 of ${matches.length} styles. Refine the search to see more.`;
        list.append(more);
    }
}

async function chooseStyle(id) {
    let next;
    try {
        next = await localJSON(`/api/csl/styles/${encodeURIComponent(id)}`);
    } catch (error) {
        setStatus(error.message, true);
        return;
    }
    const previous = documentStyle;
    documentStyle = next;
    const picker = document.querySelector("#style-picker");
    picker.open = false;
    document.querySelector("#style-search").value = "";
    localStorage.setItem(styleSettingKey, next.id);
    Office.context.document.settings.set(styleSettingKey, next.id);
    Office.context.document.settings.saveAsync();
    showDocumentStyle();
    renderStyleList();
    if (previous?.id === next.id) return;
    const movingOutOfNotes = previous?.mode === "note" && next.mode !== "note";
    await refreshDocument(`Citations now use ${next.title}.`, { movingOutOfNotes });
}

async function importStyleFile(event) {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file) return;
    try {
        const imported = await localJSON("/api/csl/styles/import", { xml: await file.text() });
        styles = (await localJSON("/api/csl/styles")).styles;
        document.querySelector("#style-search").value = "";
        await chooseStyle(imported.id);
    } catch (error) {
        setStatus(error.message, true);
    }
}

// MARK: Library search

function scheduleSearch() {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(searchLibrary, 250);
}

async function searchLibrary() {
    const query = document.querySelector("#search").value.trim();
    let response;
    try {
        response = await nativeJSON(`/v1/search?q=${encodeURIComponent(query)}`);
    } catch (error) {
        setStatus(error.message, true);
        return;
    }
    const results = document.querySelector("#results");
    results.replaceChildren();
    for (const item of response.items) {
        const label = document.createElement("label");
        label.className = "result";
        const checkbox = document.createElement("input");
        checkbox.type = "checkbox";
        checkbox.checked = selectedSourceIDs.has(item.id);
        checkbox.addEventListener("change", () => checkbox.checked ? selectedSourceIDs.add(item.id) : selectedSourceIDs.delete(item.id));
        const details = document.createElement("span");
        const title = document.createElement("span");
        title.className = "result-title";
        title.textContent = item.title;
        const meta = document.createElement("span");
        meta.className = "result-meta";
        meta.textContent = [item.author, item.year].filter(Boolean).join(" · ");
        details.append(title, meta);
        label.append(checkbox, details);
        results.append(label);
    }
}

// MARK: Inserting and editing citations

async function insertSelectedSources() {
    if (!selectedSourceIDs.size) {
        setStatus("Select at least one library source.", true);
        return;
    }
    await insertCitation([...selectedSourceIDs], document.querySelector("#locator").value);
}

async function insertLatestCitation() {
    try {
        const pending = decodeTag((await nativeJSON("/v1/pending")).tag);
        if (!pending) throw new Error("No citation is waiting to be inserted.");
        await insertCitation(pending.sourceIDs, pending.locator);
    } catch (error) {
        setStatus(error.message, true);
    }
}

async function insertCitation(sourceIDs, locator) {
    if (!documentStyle) return;
    const tag = encodeTag({ sourceIDs, style: documentStyle.id, locator });
    const isNote = documentStyle.mode === "note";
    let preview;
    try {
        // Render first so the document never holds placeholder text if a later step fails.
        preview = await localJSON("/api/csl/render-document", {
            style: documentStyle.id,
            clusters: [{ citationID: "new", sourceIDs, locator, noteIndex: isNote ? 1 : 0 }]
        });
    } catch (error) {
        setStatus(error.message, true);
        return;
    }
    const { plain, targets } = formattingTargets(htmlRuns(preview.citations[0]?.html ?? ""));
    const inserted = await runInWord("Inserting the citation", async (context) => {
        const selection = context.document.getSelection();
        let control;
        if (isNote) {
            requireFootnotes();
            const body = selection.parentBody;
            body.load("type");
            await context.sync();
            if (body.type !== "MainDoc") throw new Error("Place the cursor in the main text to add a footnote citation.");
            const note = selection.insertFootnote(placeholder);
            control = await wrapPlaceholder(context, note.body, tag);
            control.insertText(plain, "Replace");
            note.reference.getRange("After").select();
        } else {
            control = applyCitationControl(selection.insertText(plain, "Replace").insertContentControl("RichText"), tag);
            control.getRange("After").select();
        }
        await context.sync();
        await applyFormatting(context, [{ scope: control, formatting: targets }]);
        // Every later update finds citations by this tag, so confirm Word stored it intact.
        control.load("tag");
        await context.sync();
        if (control.tag !== tag) {
            throw new Error(`Word did not keep the citation's data (stored ${control.tag?.length ?? 0} of ${tag.length} characters).`);
        }
    });
    if (inserted) await refreshDocument(isNote ? "Inserted a footnote citation." : "Inserted a citation.");
}

async function updateSelectedCitation() {
    const updated = await runInWord("Updating the selected citation", async (context) => {
        const control = context.document.getSelection().parentContentControlOrNullObject;
        control.load("tag,title,isNullObject");
        await context.sync();
        const payload = control.isNullObject || control.title !== citationTitle ? null : decodeTag(control.tag);
        if (!payload) throw new Error("Place the cursor inside a managed Brantly citation first.");
        control.tag = encodeTag({ ...payload, style: documentStyle.id, locator: document.querySelector("#locator").value });
        await context.sync();
    });
    if (updated) await refreshDocument("The selected citation was updated.");
}

function applyCitationControl(control, tag) {
    control.tag = tag;
    control.title = citationTitle;
    control.appearance = "Hidden";
    return control;
}

/// Wraps the placeholder text in a new citation control. Searching avoids depending on whether a
/// footnote's body range includes its reference mark.
async function wrapPlaceholder(context, body, tag) {
    const matches = body.search(placeholder, { matchCase: true });
    matches.load("items");
    await context.sync();
    if (!matches.items.length) throw new Error("Word did not create the footnote text.");
    return applyCitationControl(matches.items[0].insertContentControl("RichText"), tag);
}

function requireFootnotes() {
    if (!Office.context.requirements.isSetSupported("WordApi", "1.5")) {
        throw new Error("This version of Word cannot add footnotes from add-ins. Update Word to use note styles.");
    }
}

// MARK: Rendering the document

/// Every managed citation in the main text and in footnotes, in document order.
async function collectCitations(context) {
    const body = context.document.body;
    const controls = body.contentControls;
    controls.load("items/id,tag,title");
    const useNotes = Office.context.requirements.isSetSupported("WordApi", "1.5");
    const notes = useNotes ? body.footnotes : null;
    notes?.load("items");
    await context.sync();

    const noteControls = (notes?.items ?? []).map((note) => {
        const collection = note.body.contentControls;
        collection.load("items/id,tag,title");
        return collection;
    });
    await context.sync();

    const toCitation = (control) => {
        const payload = control.title === citationTitle ? decodeTag(control.tag) : null;
        return payload?.kind === "citation" ? { citationID: `cc-${control.id}`, control, payload } : null;
    };
    const footnoteIDs = new Set();
    const notesWithCitations = [];
    noteControls.forEach((collection, index) => {
        collection.items.forEach((control) => footnoteIDs.add(control.id));
        const citations = collection.items.map(toCitation).filter(Boolean);
        if (citations.length) notesWithCitations.push({ note: notes.items[index], number: index + 1, citations });
    });
    // Depending on the Word version, the body collection may also include footnote controls.
    const inline = controls.items.filter((control) => !footnoteIDs.has(control.id)).map(toCitation).filter(Boolean);

    // Count the main-text citations before each footnote so mixed documents keep their order.
    const comparisons = notesWithCitations.map(({ note }) =>
        inline.map(({ control }) => control.getRange("Whole").compareLocationWith(note.reference)));
    if (inline.length && notesWithCitations.length) await context.sync();
    const allNotes = (notes?.items ?? []).map(() => ({ inlineBefore: 0, citations: [] }));
    notesWithCitations.forEach(({ number, citations }, index) => {
        allNotes[number - 1] = {
            inlineBefore: comparisons[index].filter((result) => ["Before", "AdjacentBefore"].includes(result.value)).length,
            citations: citations.map((citation) => ({ ...citation, note: notesWithCitations[index].note }))
        };
    });
    return orderCitations(inline, allNotes);
}

/// Moves citations so they match the style: note styles keep every citation in a footnote; leaving
/// a note style returns footnotes that contain only a citation to the main text.
async function placeCitations(context, citations, movingOutOfNotes) {
    let moved = false;
    if (documentStyle.mode === "note") {
        const inline = citations.filter((citation) => citation.noteIndex === 0);
        if (inline.length) requireFootnotes();
        for (const citation of inline) {
            // Anchor after the control so deleting it cannot remove the new footnote.
            const note = citation.control.getRange("After").insertFootnote(placeholder);
            await wrapPlaceholder(context, note.body, citation.control.tag);
            citation.control.delete(false);
            moved = true;
        }
    } else if (movingOutOfNotes) {
        const byNote = new Map();
        for (const citation of citations.filter((entry) => entry.noteIndex > 0)) {
            byNote.set(citation.noteIndex, [...(byNote.get(citation.noteIndex) ?? []), citation]);
        }
        const candidates = [...byNote.values()].map((group) => {
            const text = group[0].note.body.getRange("Whole");
            text.load("text");
            return { group, text };
        });
        await context.sync();
        for (const { group, text } of candidates) {
            // Footnotes with the writer's own commentary stay in place.
            if (group.length !== 1 || !sameText(text.text, group[0].control.text)) continue;
            const space = group[0].note.reference.insertText(" ", "After");
            const inserted = space.insertText(placeholder, "After");
            space.font.superscript = false;
            inserted.font.superscript = false;
            applyCitationControl(inserted.insertContentControl("RichText"), group[0].control.tag);
            group[0].note.delete();
            moved = true;
        }
    }
    if (moved) await context.sync();
    return moved;
}

function sameText(first, second) {
    const normalize = (value) => String(value ?? "").replace(/\s+/g, " ").trim();
    return normalize(first) === normalize(second);
}

/// Re-renders every citation in document order so first, subsequent, and ibid. forms stay correct,
/// then updates the bibliography from the same processor state.
async function refreshDocument(message, { movingOutOfNotes = false, bibliography = false } = {}) {
    if (!documentStyle) return;
    const updated = await runInWord("Updating citations", async (context) => {
        let citations = await collectCitations(context);
        if (movingOutOfNotes) {
            citations.forEach((citation) => citation.control.load("text"));
            await context.sync();
        }
        if (await placeCitations(context, citations, movingOutOfNotes)) citations = await collectCitations(context);
        updateCount(citations.length);
        if (!citations.length) {
            if (bibliography) throw new Error("Insert a citation before adding a bibliography.");
            return;
        }
        const rendered = await localJSON("/api/csl/render-document", {
            style: documentStyle.id,
            clusters: citations.map((citation) => ({
                citationID: citation.citationID,
                sourceIDs: citation.payload.sourceIDs,
                locator: citation.payload.locator,
                noteIndex: citation.noteIndex
            }))
        });
        const byID = new Map(rendered.citations.map((citation) => [citation.citationID, citation]));
        const targets = [];
        for (const citation of citations) {
            const { plain, targets: formatting } = formattingTargets(htmlRuns(byID.get(citation.citationID)?.html ?? ""));
            citation.control.tag = encodeTag({ ...citation.payload, style: documentStyle.id });
            citation.control.insertText(plain || "[Missing citation]", "Replace");
            clearFormatting(citation.control.getRange("Content"));
            targets.push({ scope: citation.control, formatting });
        }
        await context.sync();
        await applyFormatting(context, targets);
        await writeBibliography(context, citations, rendered.bibliography, bibliography);
    });
    if (updated) setStatus(message);
}

async function writeBibliography(context, citations, bibliography, requested) {
    const controls = context.document.body.contentControls;
    controls.load("items/title");
    await context.sync();
    let control = controls.items.find((item) => item.title === bibliographyTitle);
    const automatic = document.querySelector("#automatic-bibliography").checked;
    if (!control && !requested && !automatic) return;
    if (!bibliography.entries.length) {
        if (requested) throw new Error(`${documentStyle.title} does not include a bibliography.`);
        return;
    }
    if (!control) control = await insertBibliographyControl(context);
    const sourceIDs = [...new Set(citations.flatMap((citation) => citation.payload.sourceIDs))];
    control.tag = encodeTag({ kind: "bibliography", sourceIDs, style: documentStyle.id });

    const entries = bibliography.entries.map((html) => formattingTargets(htmlRuns(html)));
    control.insertText(entries[0].plain, "Replace");
    const paragraphs = [control.paragraphs.getFirst()];
    for (const entry of entries.slice(1)) paragraphs.push(control.insertParagraph(entry.plain, "End"));
    paragraphs.forEach((paragraph) => {
        clearFormatting(paragraph.getRange("Content"));
        paragraph.leftIndent = bibliography.hangingIndent ? 36 : 0;
        paragraph.firstLineIndent = bibliography.hangingIndent ? -36 : 0;
        paragraph.spaceAfter = 12;
    });
    await context.sync();
    await applyFormatting(context, paragraphs.map((paragraph, index) => ({ scope: paragraph, formatting: entries[index].targets })));
}

/// Creates the bibliography at the cursor when it is in the main text, otherwise at the end.
async function insertBibliographyControl(context) {
    const selection = context.document.getSelection();
    const parentBody = selection.parentBody;
    const parentControl = selection.parentContentControlOrNullObject;
    parentBody.load("type");
    parentControl.load("isNullObject");
    await context.sync();
    const paragraph = parentBody.type === "MainDoc" && parentControl.isNullObject
        ? selection.insertParagraph(placeholder, "After")
        : context.document.body.insertParagraph(placeholder, "End");
    const control = paragraph.insertContentControl("RichText");
    control.title = bibliographyTitle;
    control.appearance = "Hidden";
    return control;
}

function clearFormatting(range) {
    range.font.italic = false;
    range.font.bold = false;
    range.font.superscript = false;
}

/// Finds each formatted run within its citation or bibliography entry and applies the formatting.
async function applyFormatting(context, scopes) {
    const searches = [];
    for (const { scope, formatting } of scopes) {
        for (const target of formatting) {
            const matches = scope.search(escapeSearchText(target.searchText), { matchCase: true });
            matches.load("items");
            searches.push({ target, matches });
        }
    }
    if (!searches.length) return;
    await context.sync();
    for (const { target, matches } of searches) {
        const range = matches.items[target.occurrence];
        if (!range) continue;
        if (target.italic) range.font.italic = true;
        if (target.bold) range.font.bold = true;
        if (target.superscript) range.font.superscript = true;
    }
    await context.sync();
}

function updateCount(count) {
    document.querySelector("#citation-count").textContent = String(count);
}

// MARK: Networking and status

async function nativeJSON(path) {
    return localJSON(`/api/native${path}`);
}

async function localJSON(path, body) {
    const response = await fetch(path, {
        method: body === undefined ? "GET" : "POST",
        headers: { "Content-Type": "application/json" },
        body: body === undefined ? undefined : JSON.stringify(body)
    });
    const value = await response.json();
    if (!response.ok) throw new Error(value.error ?? "The request could not be completed.");
    return value;
}

/// Runs a Word batch. Failures name the step and, for Office errors, the API call that failed.
async function runInWord(step, operation) {
    try {
        await Word.run(operation);
        return true;
    } catch (error) {
        console.error(step, error, error?.debugInfo);
        const location = error?.debugInfo?.errorLocation;
        const detail = [error?.message ?? String(error), location && `(${location})`].filter(Boolean).join(" ");
        setStatus(`${step} failed: ${detail}`, true);
        return false;
    }
}

function setStatus(message, isError = false) {
    const status = document.querySelector("#status");
    status.textContent = message;
    status.classList.toggle("error", isError);
}

// Exposed for diagnostics in the task pane's web inspector.
globalThis.brantlyCite = { tagPrefix, refreshDocument };
