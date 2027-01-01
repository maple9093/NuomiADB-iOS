#!/usr/bin/env python3
"""Protocol self-check mirroring the Swift implementation's pure logic:
ADB message framing/checksum, Android RSAPublicKey (Montgomery) encoding,
and PKCS#1 v1.5 SHA-1 DigestInfo signing of the 20-byte AUTH token.
Uses a throwaway openssl-generated RSA-2048 key. This validates the
algorithms/spec constants; it does not execute the Swift code."""
import struct, subprocess, tempfile, os, base64, hashlib

def enc_msg(cmd, arg0, arg1, payload=b""):
    return struct.pack("<6I", cmd, arg0, arg1, len(payload),
                       sum(payload) & 0xffffffff, cmd ^ 0xffffffff) + payload

CNXN, AUTH, OPEN, OKAY, CLSE, WRTE = 0x4e584e43, 0x48545541, 0x4e45504f, 0x59414b4f, 0x45534c43, 0x45545257
m = enc_msg(CNXN, 0x01000000, 256*1024, b"host::\0")
cmd, a0, a1, ln, csum, magic = struct.unpack("<6I", m[:24])
assert cmd == CNXN and magic == (cmd ^ 0xffffffff) and ln == 7
assert csum == sum(b"host::\0")
assert enc_msg(OPEN, 1, 0, b"shell:id\0")[24:] == b"shell:id\0"
print("message framing/checksum: OK")

# --- RSA key via openssl, parse PKCS#1 DER integers ---
with tempfile.TemporaryDirectory() as td:
    key = os.path.join(td, "k.pem")
    subprocess.run(["openssl", "genrsa", "-out", key, "2048"],
                   check=True, capture_output=True)
    der = subprocess.run(["openssl", "rsa", "-in", key, "-outform", "DER"],
                         check=True, capture_output=True).stdout

def read_tlv(data, off):
    tag = data[off]; off += 1
    ln = data[off]; off += 1
    if ln & 0x80:
        nb = ln & 0x7f
        ln = int.from_bytes(data[off:off+nb], "big"); off += nb
    return tag, data[off:off+ln], off + ln

tag, seq, _ = read_tlv(der, 0)
# openssl emits PKCS#8: SEQUENCE { version, algId, OCTET STRING(pkcs1) }
_, _v, off0 = read_tlv(seq, 0)
_, _alg, off0 = read_tlv(seq, off0)
_, octets, _ = read_tlv(seq, off0)
_, seq, _ = read_tlv(octets, 0)
ints, off = [], 0
while off < len(seq):
    t, v, off = read_tlv(seq, off)
    ints.append(int.from_bytes(v, "big"))
_, n, e, d = ints[0], ints[1], ints[2], ints[3]
assert n.bit_length() == 2048 and e == 65537
modulus_be = n.to_bytes(256, "big")

# --- Android RSAPublicKey encoding (same algorithm as ADBKey.swift) ---
words = [int.from_bytes(modulus_be[252-4*i:256-4*i], "big") for i in range(64)]
# sanity: words reconstruct modulus
assert sum(w << (32*i) for i, w in enumerate(words)) == n
inv = 1
for _ in range(5):
    inv = (inv * (2 - words[0] * inv)) & 0xffffffff
n0inv = (-inv) & 0xffffffff
assert (n0inv * words[0]) & 0xffffffff == 0xffffffff, "n0inv must satisfy n0inv*n0 = -1 mod 2^32"
# rr by 4096 doublings (Swift method) vs pow
result = 1
for _ in range(4096):
    result = (result << 1) % n
assert result == pow(2, 4096, n)
rr_words = [(result >> (32*i)) & 0xffffffff for i in range(64)]
encoded = struct.pack("<2I", 64, n0inv) + struct.pack("<64I", *words) \
        + struct.pack("<64I", *rr_words) + struct.pack("<I", e)
assert len(encoded) == 4 + 4 + 256 + 256 + 4
payload = base64.b64encode(encoded) + b" nuomi-adb@iphone\0"
assert base64.b64decode(payload.split(b" ")[0]) == encoded
print("android public key encoding (n0inv/rr/base64): OK")

# --- AUTH signature: RSA PKCS#1 v1.5, SHA-1 DigestInfo over 20-byte token ---
token = bytes(range(20))
digest_info = bytes.fromhex("3021300906052b0e03021a05000414") + token
em = b"\x00\x01" + b"\xff" * (256 - len(digest_info) - 3) + b"\x00" + digest_info
sig = pow(int.from_bytes(em, "big"), d, n).to_bytes(256, "big")
assert pow(int.from_bytes(sig, "big"), e, n).to_bytes(256, "big") == em
print("AUTH token signature format: OK")

# --- Sync framing ---
def sync_req(i, path):
    p = path.encode()
    return i.encode() + struct.pack("<I", len(p)) + p
assert sync_req("LIST", "/sdcard") == b"LIST" + struct.pack("<I", 7) + b"/sdcard"
assert sync_req("SEND", "/sdcard/Pictures/a.jpg,420").startswith(b"SEND")
print("sync framing: OK")
print("ALL SELF-TESTS PASSED")
