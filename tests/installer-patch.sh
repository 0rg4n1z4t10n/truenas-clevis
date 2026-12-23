#!/bin/bash -e

# Applies the install.py edits from docs/make.sh to a TrueNAS installer's
# install.py and checks that the boot pool gets created encrypted, with the
# key read from /run/zfs/boot-pool.key.
#
# Usage: tests/installer-patch.sh INSTALL_PY

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
SRC="${1:?usage: ${0} INSTALL_PY}"
F="$(mktemp)"
trap 'rm -f "${F}"' EXIT
cp "${SRC}" "${F}"

# The exact sed lines docs/make.sh runs against install.py.
SEDS="$(grep -E '^sed -Ei .* "\$\{F\}"$' "${ROOT}/docs/make.sh")"
[ "$(wc -l <<< "${SEDS}")" -eq 2 ] || { echo 'expected 2 sed lines in make.sh' >&2; exit 1; }
eval "${SEDS}"

diff -u "${SRC}" "${F}" || true

python3 - "${F}" << 'PY'
import ast, sys

tree = ast.parse(open(sys.argv[1]).read())
calls = []
for node in ast.walk(tree):
    if isinstance(node, ast.List):
        items = [e.value if isinstance(e, ast.Constant) else ("f-string" if isinstance(e, ast.JoinedStr) else None) for e in node.elts]
        if items[:3] == ["zpool", "create", "-f"]:
            calls.append((node, items))

if len(calls) != 1:
    sys.exit(f"expected one zpool create list, found {len(calls)}")
node, items = calls[0]

def opt(flag, value):
    return any(items[i] == flag and items[i + 1] == value for i in range(len(items) - 1))

need = [("-o", "compatibility=grub2"), ("-o", "feature@encryption=enabled"),
        ("-O", "encryption=on"), ("-O", "keyformat=passphrase")]
missing = [f"{a} {b}" for a, b in need if not opt(a, b)]

kl = [e for e in node.elts if isinstance(e, ast.JoinedStr)]
if not any("keylocation=file:///run/zfs/" in ast.unparse(e) and "BOOT_POOL" in ast.unparse(e) for e in kl):
    missing.append("-O keylocation=file:///run/zfs/{BOOT_POOL}.key")
if missing:
    sys.exit("zpool create is missing: " + ", ".join(missing))
print("zpool create args:", ast.unparse(node))
PY
