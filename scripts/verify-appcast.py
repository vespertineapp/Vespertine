#!/usr/bin/env python3
# Checks the EdDSA signature of a signed Sparkle appcast without touching the keychain and without Sparkle's tools.
#
#   scripts/verify-appcast.py appcast.xml [<SUPublicEDKey, base64>]
#
# Without a key it reads SUPublicEDKey from project.yml. Exit 0: the signature is valid. Exit 1: it is missing or
# wrong. Use this for any check made after publish.sh has run: Sparkle's `sign_update --verify` needs the private key
# even to verify, so without --ed-key-file it reads the login keychain and stops at its password prompt.
#
# The signed content is everything before the last "<!-- sparkle-signatures:\n" block, exactly as Sparkle's
# SPUExtractAppcastContent cuts it. Ed25519 is RFC 8032 section 6 (pure Python: the system python3 has no crypto).
import base64, hashlib, pathlib, re, sys

P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
I = pow(2, (P - 1) // 4, P)


def _inv(x): return pow(x, P - 2, P)


def _xrecover(y):
    xx = (y * y - 1) * _inv(D * y * y + 1) % P
    x = pow(xx, (P + 3) // 8, P)
    if (x * x - xx) % P: x = x * I % P
    if (x * x - xx) % P: raise ValueError("not a point")
    return x


def _add(p, q):
    (x1, y1, z1, t1), (x2, y2, z2, t2) = p, q
    a, b = (y1 - x1) * (y2 - x2) % P, (y1 + x1) * (y2 + x2) % P
    c, d = t1 * 2 * D * t2 % P, z1 * 2 * z2 % P
    e, f, g, h = b - a, d - c, d + c, b + a
    return (e * f % P, g * h % P, f * g % P, e * h % P)


def _mul(s, p):
    q = (0, 1, 1, 0)
    while s:
        if s & 1: q = _add(q, p)
        p = _add(p, p)
        s >>= 1
    return q


def _decode(b):
    y = int.from_bytes(b, "little")
    sign, y = y >> 255, y & (2**255 - 1)
    if y >= P: raise ValueError("bad point")
    x = _xrecover(y)
    if x & 1 != sign: x = P - x
    return (x, y, 1, x * y % P)


def _eq(p, q):
    return (p[0] * q[2] - q[0] * p[2]) % P == 0 and (p[1] * q[2] - q[1] * p[2]) % P == 0


def ed25519_verify(public, message, signature):
    if len(public) != 32 or len(signature) != 64: return False
    try:
        a, r = _decode(public), _decode(signature[:32])
    except ValueError:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= L: return False
    h = int.from_bytes(hashlib.sha512(signature[:32] + public + message).digest(), "little") % L
    by = 4 * _inv(5) % P
    bx = _xrecover(by)
    if bx & 1: bx = P - bx   # the base point's x is the even root
    base = (bx, by, 1, bx * by % P)
    return _eq(_mul(s, base), _add(r, _mul(h, a)))


def signed_content(data):
    """(content, signature_b64, length) as Sparkle's SPUExtractAppcastContent returns them, or None if unsigned."""
    start = data.rfind(b"<!-- sparkle-signatures:\n")
    if start < 0: return None
    end = data.find(b"-->", start + len(b"<!-- sparkle-signatures:\n"))
    if end < 0: return None
    block = data[start + len(b"<!-- sparkle-signatures:\n"):end].decode("utf-8")
    sig = re.search(r"^edSignature:\s*(\S+)", block, re.M)
    length = re.search(r"^length:\s*(\d+)", block, re.M)
    return data[:start], sig.group(1) if sig else None, int(length.group(1)) if length else 0


def main(argv):
    if not 2 <= len(argv) <= 3:
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    data = pathlib.Path(argv[1]).read_bytes()
    key = argv[2] if len(argv) == 3 else None
    if key is None:
        project = pathlib.Path(__file__).resolve().parent.parent / "project.yml"
        found = re.search(r"SUPublicEDKey:\s*(\S+)", project.read_text(encoding="utf-8"))
        if not found:
            print("No SUPublicEDKey in project.yml; pass the key as the second argument.", file=sys.stderr)
            return 2
        key = found.group(1)
    parts = signed_content(data)
    if parts is None or parts[1] is None:
        print("The appcast carries no signature block.", file=sys.stderr)
        return 1
    content, signature, length = parts
    try:
        public, sig = base64.b64decode(key, validate=True), base64.b64decode(signature, validate=True)
    except ValueError:
        print("The key or the signature is not valid base64.", file=sys.stderr)
        return 1
    if ed25519_verify(public, content, sig):
        print(f"OK: {argv[1]} is signed by {key}")
        return 0
    print(f"FAILED: {argv[1]} does not match the signature under {key}"
          + (f" (signed content was {length} bytes, this is {len(content)})" if length != len(content) else ""),
          file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
