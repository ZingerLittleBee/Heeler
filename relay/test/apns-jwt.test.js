import { test, suite, before } from "node:test";
import assert from "node:assert/strict";

import { createApnsSigner, JWT_MAX_AGE_MS } from "../src/apns-jwt.js";

/** Wrap a PKCS#8 DER export in the PEM framing a real .p8 file uses. */
function derToPem(der) {
  const b64 = Buffer.from(der).toString("base64");
  const lines = b64.match(/.{1,64}/g).join("\n");
  return `-----BEGIN PRIVATE KEY-----\n${lines}\n-----END PRIVATE KEY-----\n`;
}

function decodeSegment(segment) {
  return JSON.parse(Buffer.from(segment, "base64url").toString("utf8"));
}

suite("createApnsSigner", () => {
  const nowMs = 1_753_305_600_000;
  /** @type {{teamId: string, keyId: string, p8: string}} */
  let config;
  /** @type {CryptoKey} */
  let publicKey;

  before(async () => {
    const pair = await crypto.subtle.generateKey(
      { name: "ECDSA", namedCurve: "P-256" },
      true,
      ["sign", "verify"],
    );
    publicKey = pair.publicKey;
    const der = await crypto.subtle.exportKey("pkcs8", pair.privateKey);
    config = { teamId: "TEAM123456", keyId: "KEY1234567", p8: derToPem(der) };
  });

  test("re-signs once the cached token is ~50 minutes old", async () => {
    const signer = createApnsSigner();
    const first = await signer.getToken(config, nowMs);
    const second = await signer.getToken(config, nowMs + JWT_MAX_AGE_MS);
    assert.notEqual(second, first);
    const [, claims64] = second.split(".");
    assert.equal(decodeSegment(claims64).iat, (nowMs + JWT_MAX_AGE_MS) / 1000);
  });

  test("re-signs when the signing config changes", async () => {
    const signer = createApnsSigner();
    const first = await signer.getToken(config, nowMs);
    const second = await signer.getToken({ ...config, keyId: "OTHERKEY01" }, nowMs);
    assert.notEqual(second, first);
    assert.equal(decodeSegment(second.split(".")[0]).kid, "OTHERKEY01");
  });
});
