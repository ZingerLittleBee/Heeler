# Approve requests with Face ID

A tool on your Host, such as a password or key manager that Agents use, can ask you to approve something. While Heeler is open and connected to the Host, it shows the request as a card. You read it, tap **Approve**, and confirm with Face ID or Touch ID.

This is off until you pair a tool. It works with macOS and Linux Hosts.

## Pair a tool

1. Start pairing in the tool on your Host. How depends on the tool, for example `agent-keys phone heeler`.
2. In **Hosts**, open the Host, tap **Approvals**, then tap **Pair with** and the tool's name.
3. Compare the number on both screens. Tap **The Numbers Match** only if they are the same, and confirm in the tool as well. If they differ, stop on both sides.

To remove a tool, swipe it left under **Paired Tools**. Remove this device in the tool too.

If you change the Face ID or Touch ID enrollment of your device, the pairing stops working. Pair the tool again.

## When a request comes in

- **Approve** needs Face ID or Touch ID each time. A passcode isn't accepted.
- **Deny** needs no confirmation.
- Swiping the card away leaves the request unanswered. The tool keeps waiting until the request expires.
- **Request Over** means that it was answered elsewhere or the tool stopped waiting.

If a page such as a file or a form is open on top, the card waits until you close it.

## Get notified

On a **Herdr TUI** Host with the current Heeler plugin, a tool can have the plugin tell Heeler about a request:

- **Heeler is open:** the card appears by itself.
- **Heeler is closed or the device is locked:** you get an **Approval Needed** notification if [notifications](notifications.md) are on for the Host. Tap it, and the card appears once Heeler has connected. A device whose Heeler is too old to show approvals gets no notification.

The notification never says what is asked, and can't approve anything.

On other Hosts, or if the tool doesn't tell the plugin, Heeler looks every few seconds while it is open and connected, and doesn't notify you.

## For tool authors

The tool and Heeler exchange files in `~/.heeler/approvals` on the Host, over the SSH connection Heeler already has. No server is involved. The folder must be a real folder, not a link, with mode `0700`. Write each file under another name first, then rename it.

`ID` is 32 random bytes as 64 lowercase hex digits. Binary values in JSON are base64url without padding. P-256 public keys are 65 bytes, uncompressed. Files are at most 32,768 bytes. Heeler skips files that are older than 11 minutes, so keep `until`, in Unix seconds, within 10 minutes.

### Keys

- The tool has an Ed25519 key to sign requests.
- Heeler makes a P-256 key in the Secure Enclave for each pairing. Every use needs Face ID or Touch ID.

### Sealing

To seal data to a P-256 key, make a one-time P-256 key and derive an AES-256 key with HKDF-SHA256. The input is the shared secret, the salt is the one-time public key followed by the recipient's public key, and the info is the purpose. The result is the one-time public key, a 12-byte nonce, the AES-GCM ciphertext, and the 16-byte tag, in this order.

The purposes are `heeler approval box 1` and `heeler approval answer 1`.

### Pairing

1. The tool picks 32 random bytes `r` and writes `ID.pair`:

   ```json
   {"v": 1, "id": "ID", "name": "agent-keys", "tool": "<Ed25519 public key>", "commit": "<SHA-256>", "until": 1800000000}
   ```

   `commit` is the SHA-256 of `heeler approval pair commit 1\n` followed by `r`. `name` is at most 40 characters.
2. Heeler writes `ID.paired`: `{"phone": "<P-256 public key>"}`. The tool takes the file and deletes it.
3. Only now the tool writes `ID.pair` again, with `"open": "<r>"` added.
4. Both show the same number: the first 8 bytes of the SHA-256 of `heeler approval pair 1\n`, `ID`, the phone's key, the tool's key, and `r`, as a big-endian integer modulo 10^16, in four groups of four digits.

The commitment keeps another program on the Host from trying keys until the numbers match. The tool must accept only one `ID.paired` for each offer, and keep the key only after the user has confirmed the number.

### Requests

The tool writes `ID.request`:

```json
{"v": 1, "body": "<JSON text>", "sig": "<Ed25519 signature>", "box": "<sealed box>"}
```

- `body` is `{"id": "ID", "text": "…", "until": 1800000000, "reply": "<one-time P-256 public key>"}` as a string. `text` is at most 4,000 bytes and may contain line breaks, but no other control or invisible characters.
- `sig` signs `heeler approval request 1\n` followed by `body`.
- `box` is `{"secret": "…", "tool": "<Ed25519 public key>"}`, sealed to the phone's key with the purpose `heeler approval box 1`. `secret` is a value that the tool can check later and can't read itself without the phone.

Heeler writes `ID.answer`:

- **Approved:** `{"answer": "<sealed>"}`, sealed to `reply` with the purpose `heeler approval answer 1`. It contains `{"yes": true, "for": "<SHA-256 of body>", "secret": "…"}`.
- **Denied:** `{"no": true}`. It isn't authenticated, so another program of the same user can deny a request, but not approve it.

The tool must check that `for` matches the body it wrote and that `secret` is right. It must take the answer within 4 seconds, and delete its files when it stops waiting.

### Tell Heeler at once

After writing a request, and again after deleting it, run:

```
herdr plugin action invoke approval --plugin heeler
```

The call carries nothing. The plugin reads the folder itself, and sends one notification for each request it hasn't announced yet, at most 20 in 10 minutes. If it is told of a request's end, the card closes when the request was answered elsewhere.

The first call makes the plugin put an empty file named `signals` in the folder. While it is there, Heeler waits for the plugin instead of looking every few seconds. If the command fails, delete that file, so that Heeler keeps looking by itself.
