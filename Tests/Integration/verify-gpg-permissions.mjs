// Copy into a scratch directory with OpenPGP.js and the guest's public results.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createMessage, readKey, readSignature, verify } from "openpgp";

const read = name => readFileSync("results/" + name);
const keys = {};
for (const slot of [1, 2]) {
    keys[slot] = await readKey({ armoredKey: read(slot + ".asc").toString() });
}
assert.notEqual(keys[1].getFingerprint(), keys[2].getFingerprint());

async function verifyFixture(label, slot, payload, armor) {
    const signature = await readSignature({ armoredSignature: armor });
    async function check(data, key) {
        const message = await createMessage({ binary: data });
        const result = await verify({ message, signature, verificationKeys: key });
        assert.equal(result.signatures.length, 1);
        return result.signatures[0].verified;
    }
    assert.ok(await check(payload, keys[slot]));
    await assert.rejects(check(payload, keys[3 - slot]));
    await assert.rejects(check(Buffer.concat([payload, Buffer.from("changed")]), keys[slot]));
    console.log("Verified", label, "with key", slot);
}

for (const base of ["1-default", "2-switched", "2-explicit", "2-automatic",
                    "1-unassigned", "1-new-payload", "1-after-delete"]) {
    await verifyFixture(base, Number(base[0]), read(base + ".data"), read(base + ".sig").toString());
}

// Git indents continuation lines. Remove the full signature header to
// reconstruct the exact unsigned object that Git passed to bru-gpg.
const commit = read("commit").toString("utf8");
const header = commit.match(/^gpgsig (.*\n(?: .*\n)*)/m);
assert.ok(header);
const payload = Buffer.from(commit.replace(header[0], ""));
await verifyFixture("Git commit", 2, payload, header[1].replace(/^ /gm, ""));
