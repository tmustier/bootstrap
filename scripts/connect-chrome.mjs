#!/usr/bin/env node
// Makes UI Harness's first connection to Chrome and takes its first screenshot, answering the boxes
// macOS and Chrome show for them, so Pi can use both from its first turn. UI Harness's background
// process keeps the Chrome connection after this exits. Exits 3, having taken only the screenshot, if
// Chrome doesn't allow connections: bootstrap allows them only in a Chrome that has never opened.
//
//   connect-chrome.mjs <ui-harness root> <macos-access.js>
import { execFile, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout } from "node:timers/promises";

const [root, access] = process.argv.slice(2);
const log = (text) => console.log(`${new Date().toTimeString().slice(0, 8)} ${text}`);
const boxes = [
	["com.apple.UserNotificationCenter", "local network", "Allow"], // Chrome finding devices
	["com.apple.UserNotificationCenter", "bypass", "Allow"], // the terminal taking screenshots
	["com.google.Chrome", "remote debugging", "Allow"], // UI Harness connecting to Chrome
];
const run = (file, args) => new Promise((done) => execFile(file, args, (error, stdout) => done(error ? "" : stdout.trim())));

await run("/usr/bin/open", ["-g", "-a", "Google Chrome"]);
// Chrome writes this once it accepts connections; its very first start can take a while.
const chrome = join(homedir(), "Library/Application Support/Google/Chrome");
const port = join(chrome, "DevToolsActivePort");
const allowed = JSON.parse(readFileSync(join(chrome, "Local State"), "utf8")).devtools?.remote_debugging?.["user-enabled"] === true;
// An organisation's policy can forbid them whatever the setting says, and Chrome doesn't report that,
// so in the end leave it to Pi. agent-default (not a user rule): 2026-12-22. The slowest seen was 35 s.
const giveUp = Date.now() + 120_000;
while (allowed && !existsSync(port) && Date.now() < giveUp) await setTimeout(200);
const connect = allowed && existsSync(port);
log(connect ? "Chrome accepts connections" : "Chrome doesn't allow connections");
const server = spawn(`${root}/bin/ui-harness`, ["mcp"], {
	env: { ...process.env, BH_COMPUTER_USE_COMMAND: `${root}/UI Harness Mac Tools.app/Contents/MacOS/ui-harness-mac-tools` },
	stdio: ["pipe", "pipe", "inherit"],
});
const waiting = new Map();
createInterface({ input: server.stdout }).on("line", (line) => {
	const message = JSON.parse(line);
	waiting.get(message.id)?.(message);
});
let id = 0;
const send = (message) => server.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", ...message })}\n`);
const request = (method, params) => new Promise((done) => { waiting.set(++id, done); send({ id, method, params }); });
const call = async (name) => {
	const { result, error } = await request("tools/call", { name, arguments: {} });
	const text = error?.message ?? result.content.map((c) => c.text ?? `[${c.type}]`).join(" ");
	log(`${name}: ${error || result.isError ? "failed: " : "ok "}${text.slice(0, 200)}`);
	return !(error || result.isError);
};

await request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "bootstrap", version: "1" } });
send({ method: "notifications/initialized" });
let finished = false;
const answering = (async () => {
	while (!finished) {
		for (const box of boxes) {
			const said = await run("/usr/bin/osascript", ["-l", "JavaScript", access, "answer", ...box]);
			if (!said) continue;
			log(said);
			// Chrome ignores a click that closely follows another, so pressing again at once would
			// keep blocking the next press. agent-default (not a user rule): 2026-12-21.
			await setTimeout(2000);
		}
	}
})();
const results = await Promise.all([...(connect ? [call("browser_page_info")] : []), call("computer_screenshot_screen")]);
finished = true;
await answering;
server.kill();
process.exit(!results.every(Boolean) ? 1 : connect ? 0 : 3);
