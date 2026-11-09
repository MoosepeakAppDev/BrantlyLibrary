import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const scriptsDirectory = path.dirname(fileURLToPath(import.meta.url));
const projectDirectory = path.dirname(scriptsDirectory);
const label = "dev.brantly.word-addin";
const launchAgents = path.join(os.homedir(), "Library", "LaunchAgents");
const plistPath = path.join(launchAgents, `${label}.plist`);
const userDomain = `gui/${process.getuid()}`;

function xml(value) {
    return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
}

function bootout() {
    try { execFileSync("/bin/launchctl", ["bootout", userDomain, plistPath], { stdio: "ignore" }); } catch { }
}

if (process.argv[2] === "restart") {
    if (!fs.existsSync(plistPath)) {
        console.log("Brantly Cite is not installed as a service. Run `npm run install-service` first.");
        process.exit(1);
    }
    execFileSync("/bin/launchctl", ["kickstart", "-k", `${userDomain}/${label}`]);
    console.log("Brantly Cite restarted with the current add-in files.");
    process.exit(0);
}

if (process.argv[2] === "uninstall") {
    bootout();
    fs.rmSync(plistPath, { force: true });
    console.log("Brantly Cite will no longer start automatically.");
    process.exit(0);
}

fs.mkdirSync(launchAgents, { recursive: true });
const serverPath = path.join(projectDirectory, "server.mjs");
const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${label}</string>
<key>ProgramArguments</key><array><string>${xml(process.execPath)}</string><string>${xml(serverPath)}</string></array>
<key>WorkingDirectory</key><string>${xml(projectDirectory)}</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>/tmp/${label}.log</string>
<key>StandardErrorPath</key><string>/tmp/${label}.error.log</string>
</dict></plist>`;
fs.writeFileSync(plistPath, plist);
bootout();
execFileSync("/bin/launchctl", ["bootstrap", userDomain, plistPath]);
console.log("Brantly Cite will now start automatically when you sign in.");
