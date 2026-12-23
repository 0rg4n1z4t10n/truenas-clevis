# 1. Unlocking through a Tang server that may answer with the wrong Y

Status: accepted, 2026-12-23. Replaces the key wrapping shipped in v0.0.6.

## Decision

Keep the standard binding format (`ECDH-ES` with `A256GCM`). When decrypting, check the server's answer Y against the binding's authentication tag, then check -Y, and write the secret only after one of them has passed.

This is the second of the two designs compared below ("B"), changed in three ways after testing it. It keeps the core of Pedro's idea, trying both points in the client, and drops the switch to key wrapping. Two things decided it:

1. **Bindings that already exist work with a secure-element server.** Key wrapping only helps bindings made with it.
2. **Every other clevis can still read our bindings, and only one script is patched.** Key wrapping changes the format and, as built, also needed a patched jose.

Bindings made with v0.0.6 keep working, with nothing to redo.

## The problem

Tang recovery (ECMR) needs a full point. The client sends X = C + E, the server returns Y = s·X, and the client computes the shared key K = Y - e·S. A server whose key s is in a Secure Enclave, a KMS, a YubiHSM or an ATECC608B can only run ECDH, which gives out the X coordinate of Y. It can rebuild the Y coordinate from the curve equation, but there are two answers, Y and -Y, and it cannot tell which is right. A stock client fails when it gets the wrong one, about half of the time.

## How the idea developed

Pedro raised this in [latchset/tang#159](https://github.com/latchset/tang/issues/159), where the discussion went through these steps:

| When | Proposal | Outcome |
|---|---|---|
| 18 Oct 2025 | Store a parity hint for Y | Pedro withdrew it: the client cannot know the parity of a point it has not seen. |
| 19 Oct | Store a hash of the secret and the IV, try the other Y if it does not match | npmccallum: "Doesn't the JWE already provide integrity? If so, just use that." |
| 26 Oct | Store a check point derived from the shared key (`vkp`) | Pedro's reason: jose given a wrong key "will happily give you a bunch of random data". |
| 9 Nov | Parity again, after tsmish pointed to ANSI X9.62 | tsmish showed with numbers that the parities of the two points are unrelated. |
| 9 Nov | Try both points | npmccallum: "Why not just brute force?", provided the algorithm protects integrity. When Pedro said that a wrong key gives garbage: "You need to pick a different algorithm." |
| 10 Nov | **Key wrapping, `ECDH-ES+A256KW`, and try both** (Pedro's proof of concept) | No verdict. npmccallum is no longer a maintainer, and no current maintainer has answered. |
| 17 Nov | tsmish: multiply by a blinding factor instead of adding one, so that Y never matters | Cleaner, but a new protocol that nobody has reviewed. Not pursued here. |

So key wrapping was a direct answer to the last advice in the issue, and it does what it was meant to do. What this comparison adds is the reason jose looked as if it had no integrity check. Up to v15, `jose jwe dec` writes the plaintext out while it decrypts and checks the GCM tag at the end. With a wrong key it prints garbage, says nothing, and only the exit status is 1 (seen with jose 13 and 14). The check was there all along, but easy to miss. jose 16, released on 15 December 2026, writes nothing until the tag has passed.

## The two designs

**A. Key wrapping (v0.0.6).** New bindings use `ECDH-ES+A256KW`: the shared key wraps a random content key, and unwrapping fails with a wrong one before any plaintext appears. Decryption tries both points, the second one made with a new `jose jwk pub --flip`. Bindings with plain `ECDH-ES` get one attempt, as in stock clevis. The version judged here is the repaired one (clevis `4a2a5f7`, jose `7b530be`), not the original proof of concept, whose bugs say nothing about the design.

**B. Standard bindings, both points checked by the tag.** Proposed in the review of this project (finding 4). Bindings do not change. Decryption tries both points on any binding and keeps the one whose GCM tag verifies.

The review's own snippet for B was wrong. It kept the plaintext in a shell variable, which drops NUL bytes and trailing newlines, and still reported success. `sss` shares are binary, so `sss` bindings broke at random. What we ship differs from it:

- It decrypts once with the output thrown away, looks at the exit status, and only then decrypts to the output. The plaintext never passes through a shell variable, and nothing unverified comes out with any jose.
- It needs no jose patch. ECMR in stock jose already subtracts points, so -(e·S) is (S - e·S) - S, and Y - (-(e·S)) has the same X coordinate as the shared key made from -Y. Only that X coordinate is used to derive the key.
- It decrypts key-wrapped bindings too, so those made with v0.0.6 keep working.

## Test results

Each client was run on the same bindings against a real tangd, behind a proxy that changes its answers like a secure-element server would. Scripts and the full table, 10 clients by 34 cases, are in [0001-tests](0001-tests/results.md).

| Case | Stock clevis 23, jose 14 | A (v0.0.6) | A on jose 16 | B on jose 13, 14, 16 |
|---|---|---|---|---|
| Existing `ECDH-ES` binding, right Y | ok | ok | ok | ok |
| Existing `ECDH-ES` binding, flipped Y | fails, writes garbage | fails, writes garbage | fails | **ok** |
| Existing `ECDH-ES` binding, server rebuilds Y from X (16 runs) | 10 of 16 | 8 of 16 | 8 of 16 | **16 of 16** |
| Key-wrapped binding, right Y | ok | ok | ok | ok |
| Key-wrapped binding, flipped Y | fails | ok | ok | ok |
| Key-wrapped binding, server rebuilds Y from X (16 runs) | 9 of 16 | 16 of 16 | 16 of 16 | 16 of 16 |
| Altered ciphertext | writes garbage | writes garbage | nothing written | nothing written |
| Unrelated point, not a point, not JSON, HTTP 500 | fails | fails | fails | fails |
| `sss` over `ECDH-ES`, 1 of (flipped, right), 6 runs | 2 of 6 | 2 of 6 | 6 of 6 | 6 of 6 |
| `sss` over `ECDH-ES`, 2 of 3 and nested, with flipped servers | fails | fails | fails | **ok** |
| `sss` over key-wrapped bindings, the same | fails | ok | ok | ok |
| Binary secret; P-256 and P-384 keys | same pattern | same pattern | same pattern | ok |
| Server accepts and never answers | waits | waits | waits | waits |

- B on top of clevis 26 (the current release) and jose 16 gave the same results as B here.
- `sss` ignores the exit status of the pins it runs and only looks at the length of what they print. That is why garbage from one server spoils a set that has enough good ones, and why "writes nothing until verified" matters beyond tidiness.
- Neither design changes how long clevis waits. `clevis zfs` stops each slot after 15 seconds, and the ZFS test covers that.
- Median time to unlock, 28-byte secret, local server: stock 68 ms; A 70 to 79 ms; B 73 to 88 ms. The second decryption costs a few milliseconds.
- A also failed, with a flipped Y, on a binding whose key id is a SHA-1 thumbprint, because the script reuses the variable `alg`. Nothing makes such bindings today, and it could be fixed.

## Is it safe without key wrapping?

Yes, for this purpose. The question is only whether a wrong shared key can be told from the right one.

- With B, a wrong key passes the 128-bit GCM tag with a chance of about 1 in 2^128. With A, it passes the 64-bit check of AES key wrap with a chance of about 1 in 2^64, and the GCM tag still stands behind it. Both are out of reach.
- Trying two points tells the server nothing: no second request is sent. A server that does not hold the key gets two chances instead of one per answer, against odds that do not change in practice.
- GCM does not bind a ciphertext to a single key, so someone who chose both keys could build one that opens with either. That takes write access to the binding, and with that they could replace it outright. `clevis zfs` also checks the key against the pool before using it.

What key wrapping does offer is that a wrong key fails before any plaintext exists, whatever version of jose is used. Checking first and writing second gives the same result, and also covers altered ciphertext, where A on jose 14 still writes unverified bytes.

## Trade-offs

| | A | B |
|---|---|---|
| Existing bindings with a secure-element server | Bind again | Work as they are |
| Bindings read by stock clevis, server's Y right | Yes | Yes |
| Bindings read by clients that only know `ECDH-ES` | No. `clevis.go`, used by the Booster initramfs generator, derives the key for `ECDH-ES` only (read in its source, not run) | Yes |
| Bindings read by stock clevis, server's Y wrong | No | No |
| Patched code, without tests | clevis: 43 added lines in 2 scripts. jose: 99 added lines in 7 files, with a new public function | clevis: 32 added lines in 1 script. jose: none |
| Binding format | Changed | Unchanged |
| Work per unlock | One decryption, two if Y is wrong | Two decryptions, three if Y is wrong |

In fairness to A, it could do without its jose patch by using the same subtraction, and jose 16 fixes its output of unverified bytes. The first and third rows remain, because they come from the change of format itself.

As for the issue, B is what npmccallum asked for first: use the integrity that the JWE already has. It leaves the format alone, which should make it easier to accept, but that is a guess, since no current maintainer has said what they would take.

## Consequences

- **Bindings made with v0.0.6** (`ECDH-ES+A256KW`) unlock as before, through both kinds of server. Binding again is optional.
- **Older bindings** (`ECDH-ES`) now also unlock if their Tang key is moved into a secure element.
- **New bindings** are `ECDH-ES` again. The one step back to know about: a new binding to a server with the wrong Y does not unlock with the v0.0.6 image, which then asks for the passphrase. With an ordinary Tang server it does.
- The EFI is built with clevis from `0rg4n1z4t10n/clevis`, branch `i-159-verified-candidates`, and with Void's own jose. The patch sits on the same upstream commit as v0.0.6, so the client changes in nothing else. It applies to the script in clevis 26 without conflicts.
- The `t0rr3sp3dr0/i-159` branches of the clevis and jose forks stay as they are, as the record of design A. Nothing is built from them any more.
- The tests in the clevis fork (`pin-tang-flipped-y`) and here (`tests/zfs.sh`, `tests/e2e.py`) cover both formats, flipped answers, `sss`, altered ciphertext, and a binary secret. The first one fails with stock clevis, with A and with the review's snippet, as it should.

## Not tested

- A real HSM, KMS or Secure Enclave. A proxy stands in for one, by flipping Y or by rebuilding it from X alone.
- `clevis.go` was read, not run.
- The `tang-pqc` pin, new in clevis 26. It also uses ECMR, so it probably has the same problem with these servers. Its format does not use key wrapping, so B's approach would fit it.
- LUKS volumes unlocked through a server with the wrong Y. The clevis LUKS tests pass with the patch against ordinary Tang servers: 47 pass, the TPM test is skipped, and `bind-luks2-ext-token` fails in the sandbox with and without the patch.
