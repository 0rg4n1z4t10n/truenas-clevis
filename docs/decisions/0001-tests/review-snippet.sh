# shellcheck shell=bash
# From the review of this project, finding 4. Kept to show why it was not used as is.
ct="$(/bin/cat)"                                  # rest of the JWE, read once
for flip in "" "-f"; do
    r="$(jose jwk pub -i- $flip <<< "$rep")" || continue
    k="$(jose jwk exc -l- -r- <<< "$r$tmp")" || continue
    if pt="$(printf '%s' "$k$hdr.$ct" | jose jwe dec -k- -i-)"; then
        printf '%s' "$pt"; exit 0                  # only output verified plaintext
    fi
done
echo "Unable to decrypt with either Y candidate" >&2; exit 1
