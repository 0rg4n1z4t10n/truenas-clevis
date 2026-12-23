# Test results for decision 1

Written by `matrix.py` on 2026-12-23, with the clients that `setup.sh` builds: Ubuntu 24.04, tangd 14, OpenSSL 3.0.13.

- **ok**: the exact secret and exit status 0. Anything in bold wrote bytes that were never verified, or wrong ones.
- **hangs**: stopped after 12 seconds. The original proof of concept can hang by itself; the others only do when the server never answers.
- "The server rebuilds Y from X" always picks the even root, so it is right about half of the time.
- For the altered ciphertext and the broken answers, "fails, no output" is the right result.

### ECDH-ES binding, text secret

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | ok | ok | hangs | ok | ok | ok | ok | ok | ok | ok |
| flipped Y | **wrong bytes, exit 1** | fails, no output | **secret mixed with garbage, exit 1** | **wrong bytes, exit 1** | fails, no output | ok | ok | ok | ok | ok |
| server rebuilds Y from X, 16 runs | **wrong bytes, exit 1** (6 of 16); ok (10 of 16) | fails, no output (5 of 16); ok (11 of 16) | **secret mixed with garbage, exit 1** (15 of 16); hangs (1 of 16) | **wrong bytes, exit 1** (8 of 16); ok (8 of 16) | fails, no output (8 of 16); ok (8 of 16) | ok | ok | ok | ok | ok |
| unrelated point | **wrong bytes, exit 1** | fails, no output | hangs | **wrong bytes, exit 1** | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| not a point | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| not JSON | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| HTTP 500 | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| never answers | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs |

### ECDH-ES binding, binary secret

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | ok | ok | **secret mixed with garbage, exit 1** | ok | ok | **wrong bytes, reports success** | ok | ok | ok | ok |
| flipped Y | **wrong bytes, exit 1** | fails, no output | **secret mixed with garbage, exit 1** | **wrong bytes, exit 1** | fails, no output | **wrong bytes, reports success** | ok | ok | ok | ok |

### ECDH-ES binding, other curves, flipped Y

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| P-256 | **wrong bytes, exit 1** | fails, no output | **wrong bytes, exit 1** | **wrong bytes, exit 1** | fails, no output | ok | ok | ok | ok | ok |
| P-384 | **wrong bytes, exit 1** | fails, no output | **secret mixed with garbage, exit 1** | **wrong bytes, exit 1** | fails, no output | ok | ok | ok | ok | ok |

### ECDH-ES binding, altered ciphertext

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | **wrong bytes, exit 1** | fails, no output | **wrong bytes, exit 1** | **wrong bytes, exit 1** | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| flipped Y | **wrong bytes, exit 1** | fails, no output | **wrong bytes, exit 1** | **wrong bytes, exit 1** | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |

### sss over ECDH-ES bindings, 6 runs each

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 of: flipped, right | **wrong bytes, exit 1** (4 of 6); ok (2 of 6) | ok | fails, no output (5 of 6); hangs (1 of 6) | **wrong bytes, exit 1** (4 of 6); ok (2 of 6) | ok | ok | ok | ok | ok | ok |
| 2 of: flipped, right, down | **wrong bytes, exit 1** | fails, no output | fails, no output | **wrong bytes, exit 1** | fails, no output | ok | ok | ok | ok | ok |
| flipped and nested sss of flipped or down | **wrong bytes, exit 1** | fails, no output | fails, no output (5 of 6); hangs (1 of 6) | **wrong bytes, exit 1** | fails, no output | ok | ok | ok | ok | ok |

### ECDH-ES+A256KW binding, text secret

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | ok | ok | right bytes, but reports failure | ok | ok | ok | ok | ok | ok | ok |
| flipped Y | fails, no output | fails, no output | right bytes, but reports failure | ok | ok | ok | ok | ok | ok | ok |
| server rebuilds Y from X, 16 runs | fails, no output (7 of 16); ok (9 of 16) | fails, no output (6 of 16); ok (10 of 16) | hangs (1 of 16); right bytes, but reports failure (15 of 16) | ok | ok | ok | ok | ok | ok | ok |
| unrelated point | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| not a point | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| not JSON | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| HTTP 500 | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| never answers | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs | hangs |

### ECDH-ES+A256KW binding, binary secret

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | ok | ok | fails, no output | ok | ok | **wrong bytes, reports success** | ok | ok | ok | ok |
| flipped Y | fails, no output | fails, no output | right bytes, but reports failure | ok | ok | **wrong bytes, reports success** | ok | ok | ok | ok |

### ECDH-ES+A256KW binding, other curves, flipped Y

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| P-256 | fails, no output | fails, no output | hangs | ok | ok | ok | ok | ok | ok | ok |
| P-384 | fails, no output | fails, no output | right bytes, but reports failure | ok | ok | ok | ok | ok | ok | ok |

### ECDH-ES+A256KW binding, altered ciphertext

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| right Y | **wrong bytes, exit 1** | fails, no output | hangs | **wrong bytes, exit 1** | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |
| flipped Y | fails, no output | fails, no output | **wrong bytes, exit 1** | **wrong bytes, exit 1** | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output | fails, no output |

### sss over ECDH-ES+A256KW bindings, 6 runs each

| Case | stock 23, jose 14 | stock 26, jose 16 | original PoC | A (v0.0.6) | A, jose 16 | review snippet | B, jose 13 | B, jose 14 | B, jose 16 | B on clevis 26, jose 16 |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 of: flipped, right | ok | ok | hangs (1 of 6); ok (5 of 6) | ok | ok | fails, no output | ok | ok | ok | ok |
| 2 of: flipped, right, down | fails, no output | fails, no output | hangs (3 of 6); ok (3 of 6) | ok | ok | ok | ok | ok | ok | ok |
| flipped and nested sss of flipped or down | fails, no output | fails, no output | hangs (1 of 6); ok (5 of 6) | ok | ok | fails, no output | ok | ok | ok | ok |
