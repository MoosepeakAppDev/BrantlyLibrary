// Citation rendering for Brantly Cite, evaluated by JavaScriptCore after citeproc.js.
// Swift passes and receives JSON strings so no JavaScript objects cross the bridge.

var BrantlyCite = (function () {
    "use strict";

    function findNode(node, name) {
        if (!node || typeof node !== "object") return null;
        if (node.name === name) return node;
        var children = node.children || [];
        for (var i = 0; i < children.length; i++) {
            var found = findNode(children[i], name);
            if (found) return found;
        }
        return null;
    }

    function nodeText(node) {
        return ((node && node.children) || []).filter(function (child) { return typeof child === "string"; }).join("").trim();
    }

    /// "note" (footnotes), "numeric" ([1]-style), or "inline" (author–date).
    function styleMode(node) {
        if (node && node.attrs && node.attrs["class"] === "note") return "note";
        var macros = {};
        ((node && node.children) || []).forEach(function (child) {
            if (child && child.name === "macro" && child.attrs) macros[child.attrs.name] = child;
        });
        function usesNumber(current, seen) {
            if (!current || typeof current !== "object") return false;
            var attrs = current.attrs || {};
            if (attrs.variable && attrs.variable.split(" ").indexOf("citation-number") >= 0) return true;
            if (attrs.macro && !seen[attrs.macro]) {
                seen[attrs.macro] = true;
                if (usesNumber(macros[attrs.macro], seen)) return true;
            }
            return (current.children || []).some(function (child) { return usesNumber(child, seen); });
        }
        return usesNumber(findNode(node, "citation"), {}) ? "numeric" : "inline";
    }

    function dependentParentID(node) {
        var info = findNode(node, "info");
        var links = ((info && info.children) || []).filter(function (child) {
            return child && child.name === "link" && child.attrs && child.attrs.rel === "independent-parent";
        });
        var href = links.length ? links[0].attrs.href : null;
        return href ? href.replace(/\/+$/, "").split("/").pop() : null;
    }

    /// Parses a user-supplied .csl file and describes it.
    function parseStyle(xml) {
        var node;
        try {
            node = CSL.parseXml(String(xml));
        } catch (error) {
            throw new Error("The file is not a readable CSL style.");
        }
        if (!node || node.name !== "style" || !node.attrs || node.attrs.xmlns !== "http://purl.org/net/xbiblio/csl") {
            throw new Error("Choose a CSL style file (.csl).");
        }
        var parentID = dependentParentID(node);
        if (!parentID && !findNode(node, "citation")) throw new Error("The style has no citation layout.");
        return JSON.stringify({
            node: node,
            title: nodeText(findNode(node, "title")),
            declaredID: nodeText(findNode(node, "id")),
            parentID: parentID,
            mode: parentID ? null : styleMode(node),
            locale: node.attrs["default-locale"] || null
        });
    }

    function htmlText(html) {
        return String(html).replace(/<br\s*\/?>/gi, "\n").replace(/<[^>]+>/g, "")
            .replace(/&nbsp;/g, " ").replace(/&#38;/g, "&").replace(/&amp;/g, "&")
            .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, "\"").replace(/&#39;/g, "'");
    }

    function renderBibliography(engine) {
        var result = engine.makeBibliography();
        if (!result) return { html: "", text: "", entries: [], hangingIndent: false };
        var parameters = result[0];
        // Numeric styles split the number and text into blocks; Word needs one paragraph per entry.
        var contents = result[1].map(function (entry) {
            return entry.trim()
                .replace(/<div class="csl-left-margin">([\s\S]*?)<\/div>\s*/g, "$1 ")
                .replace(/<div class="csl-right-inline">([\s\S]*?)<\/div>/g, "$1")
                .replace(/^<div class="csl-entry">|<\/div>$/g, "")
                .trim();
        });
        var hanging = parameters.hangingindent ? "margin-left:36pt;text-indent:-36pt;" : "";
        return {
            html: contents.map(function (content) { return "<p style=\"margin:0 0 12pt 0;" + hanging + "\">" + content + "</p>"; }).join(""),
            text: contents.map(function (content) { return htmlText(content).trim(); }).join("\n\n"),
            entries: contents,
            hangingIndent: Boolean(parameters.hangingindent)
        };
    }

    var locales = {};

    /// Loads every bundled locale once; styles then pick theirs by code.
    function setLocales(json) {
        locales = JSON.parse(json);
    }

    /// Renders every citation in document order so citeproc can choose first, subsequent, and
    /// ibid. forms, then renders the bibliography from the same processor state.
    /// clusters: [{ citationID, sourceIDs, locator, noteIndex }]; noteIndex is 0 in the main text.
    // Building an engine for a large style (Chicago, APA) takes over a second in JavaScriptCore,
    // so engines are kept per style and reset before each render.
    var engines = [];
    var currentItems = {};
    var maximumEngines = 4;

    function engineFor(styleKey, styleJSON, localeCode) {
        for (var i = 0; i < engines.length; i++) {
            if (engines[i].key === styleKey) {
                var cached = engines.splice(i, 1)[0];
                engines.unshift(cached);
                return cached.engine;
            }
        }
        var locale = locales[localeCode] || locales["en-US"];
        var engine = new CSL.Engine({
            retrieveItem: function (id) { return currentItems[String(id).toLowerCase()]; },
            retrieveLocale: function () { return locale; }
        }, JSON.parse(styleJSON), "en-US");
        engines.unshift({ key: styleKey, engine: engine });
        engines.length = Math.min(engines.length, maximumEngines);
        return engine;
    }

    function renderDocument(styleKey, styleJSON, styleInfoJSON, localeCode, itemsJSON, clustersJSON) {
        var clusters = JSON.parse(clustersJSON);
        var items = {};
        JSON.parse(itemsJSON).forEach(function (item) {
            var id = String(item.id).toLowerCase();
            item.id = id;
            items[id] = item;
        });
        currentItems = items;
        var engine = engineFor(styleKey, styleJSON, localeCode);
        // Clears citations, numbering, and cached item data from the previous render.
        engine.restoreProcessorState([]);

        var rendered = {};
        var preceding = [];
        clusters.forEach(function (cluster, index) {
            var citationID = String(cluster.citationID || ("brantly-" + index));
            var noteIndex = Number(cluster.noteIndex) || 0;
            var locator = String(cluster.locator || "").trim();
            var citationItems = (cluster.sourceIDs || []).map(function (sourceID) {
                var id = String(sourceID).toLowerCase();
                if (!items[id]) throw new Error("One or more Brantly library records are unavailable.");
                return locator ? { id: id, locator: locator, label: "page" } : { id: id };
            });
            var result = engine.processCitationCluster(
                { citationID: citationID, citationItems: citationItems, properties: { noteIndex: noteIndex } }, preceding, []
            );
            // A new citation can change earlier ones (disambiguation, ibid., renumbering).
            result[1].forEach(function (update) { rendered[update[2]] = update[1]; });
            preceding.push([citationID, noteIndex]);
        });

        return JSON.stringify({
            style: JSON.parse(styleInfoJSON),
            citations: clusters.map(function (cluster, index) {
                var citationID = String(cluster.citationID || ("brantly-" + index));
                var html = rendered[citationID] || "";
                return { citationID: citationID, html: html, text: htmlText(html) };
            }),
            bibliography: renderBibliography(engine)
        });
    }

    /// Builds a style's engine ahead of the first render.
    function warmEngine(styleKey, styleJSON, localeCode) {
        engineFor(styleKey, styleJSON, localeCode);
        return "";
    }

    /// Called when imported styles change, since engines are cached by style ID.
    function clearEngines() {
        engines = [];
    }

    return { parseStyle: parseStyle, setLocales: setLocales, renderDocument: renderDocument, warmEngine: warmEngine, clearEngines: clearEngines };
}());
