import { afterEach, beforeEach, suite, test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createDecipheriv } from "node:crypto";
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, utimesSync, writeFileSync,
} from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const SCRIPT = fileURLToPath(new URL("../src/approval-action.js", import.meta.url));
const KEY = Buffer.from(Array.from({ length: 32 }, (_, i) => i));
const ID_A = "a1".repeat(32);
const ID_B = "b2".repeat(32);

let home;
let folder;
let relay;
let pushes;
let relayStatus;

const seconds = () => Math.floor(Date.now() / 1000);

function executable(name, text) {
  const path = join(home, "bin", name);
  writeFileSync(path, `#!/bin/sh\n${text}\n`);
  chmodSync(path, 0o755);
}

function request(id, { until = seconds() + 600, name = id, body } = {}) {
  const file = { v: 1, body: body ?? JSON.stringify({ id, text: "Use acme/key", until, reply: "x" }), sig: "s", box: "b" };
  writeFileSync(join(folder, `${name}.request`), JSON.stringify(file));
}

function register(entries, settings = {}) {
  writeFileSync(join(home, "config", "notifications.json"), JSON.stringify({
    v: 1,
    devices: entries.map((entry) => ({
      env: "production", key: KEY.toString("base64url"), notify: { blocked: true, done: true }, approvals: true, ...entry,
    })),
  }));
  const config = { relay_url: `http://127.0.0.1:${relay.address().port}`, retry_delay_ms: 5, approval_wait_ms: 20, ...settings };
  writeFileSync(join(home, "config", "notify.json"), JSON.stringify(config));
}

function sessions(list) {
  writeFileSync(join(home, "sessions.json"), JSON.stringify({ sessions: list }));
}

function run() {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [SCRIPT], {
      env: {
        HOME: home, PATH: `${join(home, "bin")}:/usr/bin:/bin`, HERDR_BIN_PATH: join(home, "bin", "herdr"),
        HERDR_SOCKET_PATH: "/x/herdr/herdr.sock", HERDR_PLUGIN_CONFIG_DIR: join(home, "config"),
        HERDR_PLUGIN_STATE_DIR: join(home, "state"),
      },
    });
    let stderr = "";
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("close", (code) => resolve({ code, stderr }));
  });
}

function labels() {
  const path = join(home, "herdr.log");
  if (!existsSync(path)) return [];
  return readFileSync(path, "utf8").split("\n").filter((line) => line.includes("report-metadata"));
}

function decrypt(envelope) {
  const { v, n, ct } = JSON.parse(envelope);
  const sealed = Buffer.from(ct, "base64url");
  const cipher = createDecipheriv("aes-256-gcm", KEY, Buffer.from(n, "base64url"));
  cipher.setAAD(Buffer.from(`HERDR-NOTIFY:${v}`));
  cipher.setAuthTag(sealed.subarray(-16));
  return JSON.parse(Buffer.concat([cipher.update(sealed.subarray(0, -16)), cipher.final()]).toString());
}

beforeEach(async () => {
  home = mkdtempSync(join(tmpdir(), "approval-action-"));
  folder = join(home, ".heeler", "approvals");
  for (const name of ["bin", "config", "state"]) mkdirSync(join(home, name));
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  executable("herdr", `echo "$HERDR_SOCKET_PATH $*" >> "${home}/herdr.log"
case "$1 $2" in
  "session list") cat "${home}/sessions.json" ;;
  "workspace list") echo '{"result":{"workspaces":[{"workspace_id":"w1"},{"workspace_id":"w2"}]}}' ;;
  *) echo '{}' ;;
esac`);
  executable("ioreg", "exit 1");
  sessions([{ name: "", running: true, socket_path: "/x/herdr/herdr.sock" }]);
  pushes = [];
  relayStatus = 200;
  relay = createServer((incoming, response) => {
    let raw = "";
    incoming.on("data", (chunk) => (raw += chunk));
    incoming.on("end", () => {
      pushes.push(JSON.parse(raw));
      response.writeHead(relayStatus, { "content-type": "application/json" });
      response.end("{}");
    });
  });
  await new Promise((resolve) => relay.listen(0, "127.0.0.1", resolve));
});

afterEach(async () => {
  await new Promise((resolve) => relay.close(resolve));
  rmSync(home, { recursive: true, force: true });
});

suite("approval action", () => {
  test("labels a workspace until the request ends and announces it once", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A);
    assert.deepEqual(await run(), { code: 0, stderr: "" });
    assert.equal(labels().length, 1);
    const [, label, ttl] = /^\/x\/herdr\/herdr\.sock workspace report-metadata w1 --source plugin:heeler --token heeler_approval=([0-9a-f]{16}) --ttl-ms (\d+)$/.exec(labels()[0]);
    assert.ok(!ID_A.includes(label));
    assert.ok(Number(ttl) > 590_000 && Number(ttl) <= 600_000);
    assert.equal(pushes.length, 1);
    const payload = decrypt(pushes[0].envelope);
    assert.deepEqual({ ...payload, ts: 0 }, { pane: "approval", kind: "Approval", status: "blocked", ts: 0, approval: true });
    await run();
    assert.equal(pushes.length, 1);
  });

  test("clears the label once nothing waits and sends nothing", async () => {
    register([{ token: "a".repeat(64) }]);
    await run();
    assert.match(labels()[0], /report-metadata w1 --source plugin:heeler --clear-token heeler_approval$/);
    assert.equal(pushes.length, 0);
  });

  test("announces a second request and changes the label", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A);
    await run();
    request(ID_B);
    await run();
    assert.equal(pushes.length, 2);
    assert.notEqual(labels()[0].split("--ttl-ms")[0], labels()[1].split("--ttl-ms")[0]);
    assert.equal(pushes[0].collapse, pushes[1].collapse);
  });

  test("tells every running session and each device once", async () => {
    sessions([
      { name: "", running: true, socket_path: "/x/herdr/herdr.sock" },
      { name: "work", running: true, socket_path: "/x/herdr/sessions/work/herdr.sock" },
      { name: "old", running: false, socket_path: "/x/herdr/sessions/old/herdr.sock" },
    ]);
    register([
      { token: "a".repeat(64), session: "" }, { token: "a".repeat(64), session: "work" },
      { token: "b".repeat(64), session: "work" }, { token: "c".repeat(64), notify: { blocked: false } },
    ]);
    request(ID_A);
    await run();
    assert.deepEqual(labels().map((line) => line.split(" ")[0]).sort(), ["/x/herdr/herdr.sock", "/x/herdr/sessions/work/herdr.sock"]);
    assert.deepEqual(pushes.map((push) => push.token[0]).sort(), ["a", "b"]);
  });

  test("concurrent calls announce a request once", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A);
    await Promise.all([run(), run(), run()]);
    assert.equal(pushes.length, 1);
  });

  test("ignores what isn't a waiting request", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A, { until: seconds() - 1 });
    request(ID_B, { until: seconds() + 3600 });
    request("c3".repeat(32), { name: "d4".repeat(32) });
    request("e5".repeat(32), { body: "nonsense" });
    writeFileSync(join(home, "elsewhere"), JSON.stringify({ body: JSON.stringify({ id: "f6".repeat(32), until: seconds() + 60 }) }));
    symlinkSync(join(home, "elsewhere"), join(folder, `${"f6".repeat(32)}.request`));
    writeFileSync(join(folder, `${"07".repeat(32)}.request`), "x".repeat(40_000));
    writeFileSync(join(folder, "notes.request"), "{}");
    assert.equal((await run()).code, 0);
    assert.match(labels()[0], /--clear-token/);
    assert.equal(pushes.length, 0);
  });

  test("does nothing with a folder that others can write or that is missing", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A);
    chmodSync(folder, 0o777);
    assert.equal((await run()).code, 0);
    rmSync(folder, { recursive: true });
    assert.equal((await run()).code, 0);
    assert.deepEqual([labels().length, pushes.length, existsSync(folder)], [0, 0, false]);
  });

  test("leaves out an app that cannot show an approval", async () => {
    register([{ token: "a".repeat(64), approvals: undefined }, { token: "b".repeat(64) }]);
    request(ID_A);
    await run();
    assert.deepEqual(pushes.map((push) => push.token), ["b".repeat(64)]);
  });

  test("gives someone at this machine time to answer here first", async () => {
    executable("ioreg", `echo '"HIDIdleTime" = 1000000000'`);
    register([{ token: "a".repeat(64) }], { approval_wait_ms: 1500 });
    request(ID_A);
    const answered = run();
    while (labels().length === 0) await sleep(20);
    rmSync(join(folder, `${ID_A}.request`));
    await answered;
    assert.equal(pushes.length, 0);
    request(ID_B);
    await run();
    assert.equal(pushes.length, 1);
  });

  test("limits how many requests it announces", async () => {
    register([{ token: "a".repeat(64) }]);
    const claims = join(home, "state", "approvals");
    mkdirSync(claims);
    for (let i = 0; i < 20; i += 1) writeFileSync(join(claims, `n${i}`), "");
    request(ID_A);
    await run();
    assert.equal(pushes.length, 0);
    const old = seconds() - 7200;
    for (const name of readdirSync(claims)) utimesSync(join(claims, name), old, old);
    await run();
    assert.equal(pushes.length, 1);
    assert.deepEqual(readdirSync(claims), [ID_A]);
  });

  test("forgets a dead device and reports a relay that refuses", async () => {
    register([{ token: "a".repeat(64) }]);
    request(ID_A);
    relayStatus = 410;
    assert.equal((await run()).code, 0);
    assert.deepEqual(JSON.parse(readFileSync(join(home, "config", "notifications.json"), "utf8")).devices, []);
    register([{ token: "b".repeat(64) }]);
    request(ID_B);
    relayStatus = 400;
    const { code, stderr } = await run();
    assert.equal(code, 1);
    assert.ok(!stderr.includes("b".repeat(64)) && !stderr.includes(ID_B));
  });

  test("marks the folder so that the app needn't look repeatedly", async () => {
    register([]);
    await run();
    assert.ok(existsSync(join(folder, "signals")));
  });
});
