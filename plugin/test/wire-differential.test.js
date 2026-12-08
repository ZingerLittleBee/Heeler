import { test, suite } from "node:test";
import assert from "node:assert/strict";
import { createDecipheriv } from "node:crypto";

import {
  encodePairingCode,
  decodePairingCode,
  PairingCodeError,
} from "../src/envelope.js";
import {
  encryptNotificationEnvelope,
  notificationKeyId,
  NotificationEnvelopeError,
} from "../src/notification-envelope.js";
import {
  encryptActivityEnvelope,
  decryptActivityEnvelope,
  canonicalActivityPlaintext,
  activityKeyId,
  ActivityEnvelopeError,
} from "../src/activity-envelope.js";
import {
  FRAME_KIND,
  encodeFrame,
  creditFrame,
  FrameDecoder,
  LineBuffer,
} from "../helper/core/frames.js";

const MASK_64 = 0xffffffffffffffffn;

class SplitMix64 {
  constructor(seed) {
    this.state = BigInt(seed) & MASK_64;
  }

  next() {
    this.state = (this.state + 0x9e3779b97f4a7c15n) & MASK_64;
    let z = this.state;
    z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK_64;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK_64;
    return (z ^ (z >> 31n)) & MASK_64;
  }

  nextBool(numerator = 1, denominator = 2) {
    return this.nextInt(0, denominator - 1) < numerator;
  }

  nextInt(min, max) {
    const span = BigInt(max - min + 1);
    return min + Number(this.next() % span);
  }

  pick(values) {
    return values[this.nextInt(0, values.length - 1)];
  }

  nextBytes(count) {
    const out = Buffer.alloc(count);
    let offset = 0;
    while (offset < count) {
      let word = this.next();
      const take = Math.min(8, count - offset);
      for (let i = 0; i < take; i += 1) {
        out[offset + i] = Number(word & 0xffn);
        word >>= 8n;
      }
      offset += take;
    }
    return out;
  }

  chunkSplits(buffer, maxChunks = 14) {
    if (buffer.length === 0) return [Buffer.alloc(0)];
    const target = this.nextInt(1, Math.min(maxChunks, buffer.length + 2));
    const chunks = [];
    let cursor = 0;
    for (let step = 0; step < target; step += 1) {
      if (step === target - 1) {
        chunks.push(buffer.subarray(cursor));
        break;
      }
      const remaining = buffer.length - cursor;
      const take = remaining === 0 ? 0 : this.nextInt(0, remaining);
      chunks.push(buffer.subarray(cursor, cursor + take));
      cursor += take;
    }
    return chunks;
  }
}

const IDENT_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-";
const UNICODE_TOKENS = [
  "a", "Z", "9", "/", "-", "_", ":", ".", " ",
  "中", "文", "测", "试", "日", "本", "語", "한", "글", "é",
  "🚀", "⚙\uFE0F", "tilde~", "quote'x",
];

function randomIdent(rng, minLen, maxLen) {
  const len = rng.nextInt(minLen, maxLen);
  let out = "";
  for (let i = 0; i < len; i += 1) {
    out += IDENT_CHARS[rng.nextInt(0, IDENT_CHARS.length - 1)];
  }
  return out;
}

function randomDisplayText(rng, minTokens, maxTokens, maxCodeUnits = 256) {
  const count = rng.nextInt(minTokens, maxTokens);
  let out = "";
  for (let i = 0; i < count; i += 1) {
    const token = rng.pick(UNICODE_TOKENS);
    if (out.length + token.length > maxCodeUnits) break;
    out += token;
  }
  return out.length === 0 ? "x" : out;
}

function randomFingerprint(rng) {
  const digest = rng.nextBytes(32);
  return `SHA256:${digest.toString("base64").replace(/=+$/, "")}`;
}

function flipOneBit(buffer, rng) {
  const copy = Buffer.from(buffer);
  const idx = rng.nextInt(0, copy.length - 1);
  copy[idx] ^= 1 << rng.nextInt(0, 7);
  return copy;
}

function tamperEnvelopeField(envelopeString, field, rng) {
  const parsed = JSON.parse(envelopeString);
  const bytes = Buffer.from(parsed[field], "base64url");
  parsed[field] = flipOneBit(bytes, rng).toString("base64url");
  return JSON.stringify(parsed);
}

suite("SplitMix64 cross-language PRNG reference", () => {
  test("matches Swift SeededPRNG bit-for-bit on reference seed", () => {
    const rng = new SplitMix64(0x0123456789abcdefn);
    assert.equal(rng.next(), 0x157a3807a48faa9dn);
    assert.equal(rng.next(), 0xd573529b34a1d093n);
  });
});

suite("Pairing Code randomized differential properties", () => {
  test("v1 pairing codes round-trip across 120 seeded payloads", () => {
    const rng = new SplitMix64(0x50a10001n);
    for (let i = 0; i < 120; i += 1) {
      const addrCount = rng.nextInt(1, 4);
      const addresses = [];
      for (let j = 0; j < addrCount; j += 1) {
        const mode = rng.nextInt(0, 3);
        if (mode === 0) {
          addresses.push(`10.${rng.nextInt(0, 255)}.${rng.nextInt(0, 255)}.${rng.nextInt(1, 254)}`);
        } else if (mode === 1) {
          addresses.push(`fd7a:115c:a1e0::${rng.nextInt(1, 65535).toString(16)}`);
        } else {
          addresses.push(`${randomIdent(rng, 2, 12)}.local`);
        }
      }
      const port = i === 0 ? 1 : i === 1 ? 65535 : rng.nextInt(1, 65535);
      const username = i % 5 === 0 ? `用户_${randomIdent(rng, 1, 6)}` : randomIdent(rng, 1, 20);
      const hostKeyFingerprint = randomFingerprint(rng);
      const withBootstrap = rng.nextBool();
      const payload = {
        addresses,
        port,
        username,
        hostKeyFingerprint,
        ...(withBootstrap
          ? {
              bootstrapSeed: rng.nextBytes(32),
              expiresAt: 1_750_000_000 + rng.nextInt(1, 50_000_000),
            }
          : {}),
      };

      const encoded = encodePairingCode(payload);
      assert.ok(encoded.startsWith("HERDR-PAIR:1:"));
      const decoded = decodePairingCode(encoded);
      assert.deepEqual(decoded.addresses, payload.addresses);
      assert.equal(decoded.port, payload.port);
      assert.equal(decoded.username, payload.username);
      assert.equal(decoded.hostKeyFingerprint, payload.hostKeyFingerprint);
      if (withBootstrap) {
        assert.deepEqual(decoded.bootstrapSeed, payload.bootstrapSeed);
        assert.equal(decoded.expiresAt, payload.expiresAt);
      } else {
        assert.equal(decoded.bootstrapSeed, undefined);
        assert.equal(decoded.expiresAt, undefined);
      }
    }
  });

  test("v2 and v3 pairing codes encode canonically and enforce socket path limits", () => {
    const rng = new SplitMix64(0x50a10002n);
    for (let i = 0; i < 80; i += 1) {
      const base = {
        addresses: ["100.64.0.1"],
        port: rng.nextInt(1, 65535),
        username: randomIdent(rng, 1, 14),
        hostKeyFingerprint: randomFingerprint(rng),
      };
      if (i % 2 === 0) {
        const rawSession = randomIdent(rng, 1, 10);
        const sessionName = rawSession === "." || rawSession === ".." ? `s${i}` : rawSession;
        const socketPath = i % 4 === 0
          ? `/tmp/${randomIdent(rng, 1, 8)}/herdr/herdr.sock`
          : `/tmp/herdr/sessions/${sessionName}/herdr.sock`;
        const herdrPath = `/usr/local/bin/herdr-${randomIdent(rng, 1, 6)}`;
        const code = encodePairingCode({ ...base, socketPath, herdrPath });
        assert.ok(code.startsWith("HERDR-PAIR:2:"));
        assert.throws(
          () => decodePairingCode(code),
          (err) => err instanceof PairingCodeError && err.code === "unsupported_version",
        );
      } else {
        const code = encodePairingCode({ ...base, machine: true });
        assert.ok(code.startsWith("HERDR-PAIR:3:"));
        assert.throws(
          () => decodePairingCode(code),
          (err) => err instanceof PairingCodeError && err.code === "unsupported_version",
        );
      }
    }

    const oversizedSocket = `/${"a".repeat(80)}/herdr/herdr.sock`;
    assert.ok(Buffer.byteLength(oversizedSocket, "utf8") > 96);
    assert.throws(
      () =>
        encodePairingCode({
          addresses: ["127.0.0.1"],
          port: 22,
          username: "dev",
          hostKeyFingerprint: randomFingerprint(rng),
          socketPath: oversizedSocket,
          herdrPath: "/usr/bin/herdr",
        }),
      (err) => err instanceof PairingCodeError && err.code === "bad_payload",
    );
  });

  test("mutated and corrupted pairing codes yield typed PairingCodeError", () => {
    const rng = new SplitMix64(0x50a10003n);
    const valid = encodePairingCode({
      addresses: ["10.0.0.1"],
      port: 2222,
      username: "alice",
      hostKeyFingerprint: randomFingerprint(rng),
      bootstrapSeed: rng.nextBytes(32),
      expiresAt: 1_760_000_000,
    });
    for (let i = 0; i < 100; i += 1) {
      const buf = Buffer.from(valid, "utf8");
      const mutated = flipOneBit(buf, rng).toString("utf8");
      try {
        decodePairingCode(mutated);
      } catch (err) {
        assert.ok(err instanceof PairingCodeError);
        assert.ok(
          ["bad_prefix", "unsupported_version", "bad_encoding", "bad_payload"].includes(err.code),
        );
      }
    }
  });
});

suite("Notification and Activity envelope randomized differential properties", () => {
  test("notification envelopes encrypt canonically across boundary lengths and Unicode", () => {
    const rng = new SplitMix64(0x50a20001n);
    const notifyAAD = Buffer.from("HERDR-NOTIFY:1", "utf8");
    for (let i = 0; i < 100; i += 1) {
      const key = rng.nextBytes(32);
      const nonce = rng.nextBytes(12);
      const boundaryMax = i === 0 ? "x".repeat(256) : undefined;
      const payload = {
        paneId: `w${rng.nextInt(0, 99)}:p${rng.nextInt(0, 99)}`,
        agentKind: rng.pick(["claude", "codex", "agy", "opencode", "grok", "custom"]),
        status: rng.pick(["working", "blocked", "idle", "error", "future_status"]),
        timestamp: 1_700_000_000 + rng.nextInt(1, 100_000_000),
        project: boundaryMax ?? (rng.nextBool() ? randomDisplayText(rng, 1, 10) : null),
        title: rng.nextBool() ? randomDisplayText(rng, 1, 18) : "",
        tab: rng.nextBool() ? randomDisplayText(rng, 1, 8) : undefined,
        directory: rng.nextBool() ? `~/${randomDisplayText(rng, 1, 8)}` : null,
      };
      const envelope = encryptNotificationEnvelope(payload, key, { nonce });
      const parsed = JSON.parse(envelope);
      assert.equal(parsed.v, 1);
      assert.equal(parsed.kid, notificationKeyId(key));
      assert.equal(parsed.n, nonce.toString("base64url"));

      const ct = Buffer.from(parsed.ct, "base64url");
      const decipher = createDecipheriv("aes-256-gcm", key, nonce);
      decipher.setAAD(notifyAAD);
      decipher.setAuthTag(ct.subarray(ct.length - 16));
      const plaintext = Buffer.concat([
        decipher.update(ct.subarray(0, ct.length - 16)),
        decipher.final(),
      ]).toString("utf8");
      const decoded = JSON.parse(plaintext);
      assert.equal(decoded.pane, payload.paneId);
      assert.equal(decoded.kind, payload.agentKind);
      assert.equal(decoded.status, payload.status);
      assert.equal(decoded.ts, payload.timestamp);

      assert.throws(
        () => decryptActivityEnvelope(envelope, key),
        (err) => err instanceof ActivityEnvelopeError && err.code === "decrypt_failed",
      );
    }

    assert.throws(
      () =>
        encryptNotificationEnvelope(
          {
            paneId: "w1:p1",
            agentKind: "claude",
            status: "blocked",
            timestamp: 1_750_000_000,
            title: "y".repeat(257),
          },
          rng.nextBytes(32),
        ),
      (err) => err instanceof NotificationEnvelopeError && err.code === "bad_payload",
    );
  });

  test("activity envelopes round-trip and reject tampered ciphertexts, tags, nonces, and keys", () => {
    const rng = new SplitMix64(0x50a20002n);
    for (let i = 0; i < 100; i += 1) {
      const key = rng.nextBytes(32);
      const nonce = rng.nextBytes(12);
      const agentCount = rng.nextInt(0, 5);
      const agents = [];
      for (let j = 0; j < agentCount; j += 1) {
        const hasRows = rng.nextBool();
        agents.push({
          pane: `w${j}:p${rng.nextInt(0, 99)}`,
          kind: rng.pick(["claude", "codex", "agy", "opencode", "grok"]),
          ...(rng.nextBool() ? { name: randomDisplayText(rng, 1, 4, 48) } : {}),
          ...(rng.nextBool() ? { workspace: randomDisplayText(rng, 1, 4, 48) } : {}),
          status: rng.pick(["working", "blocked", "idle", "error"]),
          ...(rng.nextBool() ? { title: randomDisplayText(rng, 1, 8, 96) } : {}),
          ...(hasRows
            ? {
                rows: [
                  [
                    {
                      text: randomDisplayText(rng, 1, 3, 24),
                      ...(rng.nextBool() ? { fg: "accent" } : {}),
                      ...(rng.nextBool() ? { bold: true } : {}),
                      ...(rng.nextBool() ? { dim: false } : {}),
                    },
                  ],
                ],
              }
            : {}),
        });
      }
      const plaintext = {
        v: 1,
        host: randomDisplayText(rng, 1, 4, 48),
        agents,
      };
      const envelope = encryptActivityEnvelope(plaintext, key, { nonce });
      assert.equal(JSON.parse(envelope).kid, activityKeyId(key));

      const opened = decryptActivityEnvelope(envelope, key);
      assert.equal(JSON.stringify(opened), canonicalActivityPlaintext(plaintext));

      const tamperedCt = tamperEnvelopeField(envelope, "ct", rng);
      assert.throws(
        () => decryptActivityEnvelope(tamperedCt, key),
        (err) => err instanceof ActivityEnvelopeError && err.code === "decrypt_failed",
      );

      const tamperedNonce = tamperEnvelopeField(envelope, "n", rng);
      assert.throws(
        () => decryptActivityEnvelope(tamperedNonce, key),
        (err) => err instanceof ActivityEnvelopeError && err.code === "decrypt_failed",
      );

      const wrongKey = flipOneBit(key, rng);
      assert.throws(
        () => decryptActivityEnvelope(envelope, wrongKey),
        (err) => err instanceof ActivityEnvelopeError && err.code === "decrypt_failed",
      );
    }
  });
});

suite("Herdr-Core frames randomized differential properties", () => {
  test("FrameDecoder round-trips arbitrary chunk splits and skips unknown kinds", () => {
    const rng = new SplitMix64(0x50a30001n);
    const kindValues = Object.values(FRAME_KIND);
    for (let i = 0; i < 100; i += 1) {
      const count = rng.nextInt(1, 12);
      const expected = [];
      const encodedParts = [];
      for (let j = 0; j < count; j += 1) {
        if (rng.nextBool(1, 5)) {
          const unknownPayload = rng.nextBytes(rng.nextInt(0, 32));
          const header = Buffer.alloc(9);
          header.writeUInt32LE(rng.nextInt(0, 1000), 0);
          header.writeUInt8(rng.nextInt(100, 250), 4);
          header.writeUInt32LE(unknownPayload.length, 5);
          encodedParts.push(Buffer.concat([header, unknownPayload]));
          continue;
        }
        const channel = j === 0 && i === 0 ? 0xffffffff : rng.nextInt(0, 0x7fffffff);
        const kind = rng.pick(kindValues);
        let payload;
        let bytes;
        if (kind === FRAME_KIND.credit) {
          const grant = rng.nextInt(1, 1_000_000);
          bytes = creditFrame(channel, grant);
          payload = bytes.subarray(9);
        } else if (kind === FRAME_KIND.close) {
          payload = Buffer.alloc(0);
          bytes = encodeFrame({ channel, kind, payload });
        } else if (kind === FRAME_KIND.resize) {
          payload = Buffer.alloc(4);
          payload.writeUInt16LE(rng.nextInt(1, 400), 0);
          payload.writeUInt16LE(rng.nextInt(1, 200), 2);
          bytes = encodeFrame({ channel, kind, payload });
        } else if (kind === FRAME_KIND.focus) {
          payload = Buffer.from([rng.nextBool() ? 1 : 0]);
          bytes = encodeFrame({ channel, kind, payload });
        } else {
          payload = rng.nextBytes(rng.nextInt(0, 256));
          bytes = encodeFrame({ channel, kind, payload });
        }
        expected.push({ channel, kind, payload });
        encodedParts.push(bytes);
      }

      const wire = Buffer.concat(encodedParts);
      const chunks = rng.chunkSplits(wire, 18);
      const decoder = new FrameDecoder();
      const decoded = [];
      for (const chunk of chunks) {
        decoder.append(chunk);
        for (let frame = decoder.next(); frame !== null; frame = decoder.next()) {
          decoded.push(frame);
        }
      }
      assert.equal(decoder.bufferedByteCount, 0);
      assert.equal(decoded.length, expected.length);
      for (let k = 0; k < expected.length; k += 1) {
        assert.equal(decoded[k].channel, expected[k].channel);
        assert.equal(decoded[k].kind, expected[k].kind);
        assert.deepEqual(decoded[k].payload, expected[k].payload);
      }
    }

    const oversized = Buffer.alloc(9);
    oversized.writeUInt32LE(1, 0);
    oversized.writeUInt8(FRAME_KIND.data, 4);
    oversized.writeUInt32LE(16 * 1024 * 1024 + 1, 5);
    const refusing = new FrameDecoder();
    refusing.append(oversized);
    assert.throws(() => refusing.next(), /16 MiB/);
    refusing.append(Buffer.alloc(64));
    assert.equal(refusing.bufferedByteCount, 0);
    assert.throws(() => refusing.next(), /16 MiB/);
  });

  test("LineBuffer is invariant under arbitrary chunk splits", () => {
    const rng = new SplitMix64(0x50a30002n);
    for (let i = 0; i < 80; i += 1) {
      const lineCount = rng.nextInt(1, 15);
      const expected = [];
      const pieces = [];
      for (let j = 0; j < lineCount; j += 1) {
        const text = randomDisplayText(rng, 1, 12, 120).replaceAll("\n", "");
        const buf = Buffer.from(text, "utf8");
        expected.push(buf);
        pieces.push(buf, Buffer.from([0x0a]));
        if (rng.nextBool(1, 4)) pieces.push(Buffer.from([0x0a]));
      }
      const stream = Buffer.concat(pieces);
      const chunks = rng.chunkSplits(stream, 20);
      const lb = new LineBuffer();
      const actual = [];
      for (const chunk of chunks) {
        actual.push(...lb.append(chunk));
      }
      assert.deepEqual(actual, expected);
    }
  });
});
