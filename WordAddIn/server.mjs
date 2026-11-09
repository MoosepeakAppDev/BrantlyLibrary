import https from "node:https";
import path from "node:path";
import { fileURLToPath } from "node:url";
import express from "express";
import devCerts from "office-addin-dev-certs";
import { CSLCatalog } from "./csl-engine.mjs";

const root = path.dirname(fileURLToPath(import.meta.url));
const certificates = await devCerts.getHttpsServerOptions();
const app = express();
const catalog = new CSLCatalog(path.join(root, "user-styles"));

app.use(express.json({ limit: "5mb" }));
app.use((_request, response, next) => {
    response.setHeader("Cache-Control", "no-store");
    next();
});
app.use(express.static(path.join(root, "src")));
app.get("/", (_request, response) => response.redirect("/taskpane.html"));

const nativeBaseURL = "http://127.0.0.1:19842";

app.get("/api/native/v1/status", proxyToNative);
app.get("/api/native/v1/search", proxyToNative);
app.get("/api/native/v1/pending", proxyToNative);

app.get("/api/csl/styles", async (_request, response) => {
    try {
        response.json({ styles: await catalog.listStyles() });
    } catch (error) {
        response.status(500).json({ error: error.message });
    }
});

app.get("/api/csl/styles/:id", async (request, response) => {
    try {
        response.json(await catalog.styleInfo(request.params.id));
    } catch (error) {
        response.status(404).json({ error: error.message });
    }
});

app.post("/api/csl/styles/import", async (request, response) => {
    try {
        response.json(await catalog.importStyle(request.body?.xml ?? ""));
    } catch (error) {
        response.status(400).json({ error: error.message });
    }
});

app.post("/api/csl/render-document", async (request, response) => {
    try {
        const clusters = Array.isArray(request.body?.clusters) ? request.body.clusters : [];
        const sourceIDs = [...new Set(clusters.flatMap((cluster) => cluster.sourceIDs ?? []))];
        const native = await nativeRequest("/v1/csl/items", { sourceIDs });
        response.json(await catalog.renderDocument({ style: request.body?.style, clusters, items: native.items }));
    } catch (error) {
        response.status(400).json({ error: error.message });
    }
});

async function proxyToNative(request, response) {
    const nativePath = request.originalUrl.replace("/api/native", "");
    try {
        const options = { method: request.method, headers: { "Content-Type": "application/json" } };
        if (request.method !== "GET") options.body = JSON.stringify(request.body ?? {});
        const nativeResponse = await fetch(nativeBaseURL + nativePath, options);
        const body = await nativeResponse.text();
        response.status(nativeResponse.status).type("application/json").send(body);
    } catch {
        response.status(503).json({ error: "Open Brantly Digital Library to connect Word." });
    }
}

async function nativeRequest(nativePath, body) {
    let nativeResponse;
    try {
        nativeResponse = await fetch(nativeBaseURL + nativePath, {
            method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body)
        });
    } catch {
        throw new Error("Open Brantly Digital Library to connect Word.");
    }
    const value = await nativeResponse.json();
    if (!nativeResponse.ok) throw new Error(value.error ?? "Brantly Digital Library could not complete the request.");
    return value;
}

const server = https.createServer(certificates, app);
server.on("error", (error) => {
    if (error.code !== "EADDRINUSE") throw error;
    // Usually the login service started by `npm run install-service` is already serving the add-in.
    console.log("Brantly Cite is already running at https://localhost:3000. After updating the add-in, run `npm run restart-service`.");
    process.exit(0);
});
server.listen(3000, "localhost", () => {
    console.log("Brantly Cite is available at https://localhost:3000/taskpane.html");
});
