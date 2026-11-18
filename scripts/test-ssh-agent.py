#!/usr/bin/env python3
"""Use only the disposable test-ssh-fixture key. Never contacts an SSH server."""
import os
import socket
import struct
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

path = os.path.expanduser('~/.local/share/irnbru/ssh-agent.sock')
def field(value): return struct.pack('>I', len(value)) + value
def take_field(value):
    size = struct.unpack('>I', value[:4])[0]
    assert len(value) >= size + 4
    return value[4:4+size], value[4+size:]
s = socket.socket(socket.AF_UNIX); s.settimeout(120); s.connect(path)
def exact(count):
    result = b''
    while len(result) < count:
        more = s.recv(count-len(result)); assert more; result += more
    return result
def request(packet):
    s.sendall(field(packet)); size = struct.unpack('>I', exact(4))[0]
    assert 0 < size <= 256*1024
    return exact(size)
keys = request(b'\x0b')
assert keys[:5] == b'\x0c\x00\x00\x00\x01', 'Expected exactly one disposable fixture key'
key, rest = take_field(keys[5:]); comment, rest = take_field(rest)
assert comment == b'IrnBru disposable integration fixture' and not rest, 'Refusing to use a non-fixture key'
algorithm, rest = take_field(key); public, rest = take_field(rest)
assert algorithm == b'ssh-ed25519' and not rest
payload = field(b'\x07'*32) + b'\x32' + field(b'fixture') + field(b'ssh-connection') + field(b'publickey') + b'\x01' + field(algorithm) + field(key)
packet = b'\x0d' + field(key) + field(payload) + struct.pack('>I',0)
if os.environ.get('IRNBRU_SSH_CANCEL'):
    s.sendall(field(packet)); s.close()
    print('Sent authentication request and disconnected before approval'); raise SystemExit
response = request(packet)
if os.environ.get('IRNBRU_SSH_EXPECT_DENIAL'):
    assert response == b'\x05'
    print('PASS: denied authentication returns agent failure and no signature'); raise SystemExit
assert response[0] == 14, 'Expected an authorized authentication signature'
blob, rest = take_field(response[1:]); assert not rest
signed_algorithm, rest = take_field(blob); signature, rest = take_field(rest)
assert signed_algorithm == algorithm and not rest
Ed25519PublicKey.from_public_bytes(public).verify(signature,payload)
print('PASS: live agent signature verifies against the exact authentication payload and public key')
for invalid in [b'\x11', b'\x12', b'\x1b', b'\x0bextra', packet+b'\0', packet[:-4]+struct.pack('>I',2), b'\x0d'+field(key)+field(b'SSHSIG')+b'\0'*4]:
    assert request(invalid) == b'\x05'
print('PASS: key mutation, extensions, malformed packets, unknown flags and arbitrary signing rejected')
s.close()
