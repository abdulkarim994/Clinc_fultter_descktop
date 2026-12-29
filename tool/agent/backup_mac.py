"""Authenticate the encrypted stream before decryption, independent of the public checksum."""
import hashlib
import hmac
import os
from pathlib import Path
import secrets
import sys


def auth(path, salt):
    key = hashlib.pbkdf2_hmac('sha256', os.environ['BACKUP_PASSPHRASE'].encode(),
                              b'dentshine/backup/mac/v2/' + salt, 600000)
    with path.open('rb') as src:
        return hashlib.file_digest(src, lambda: hmac.new(key, digestmod='sha256')).digest()


if __name__ == '__main__':
    encrypted, tag = map(Path, sys.argv[2:])
    if sys.argv[1] == 'sign':
        salt = secrets.token_bytes(16)
        tag.write_bytes(salt + auth(encrypted, salt))
    else:
        data = tag.read_bytes()
        if len(data) != 48 or not hmac.compare_digest(data[16:], auth(encrypted, data[:16])):
            sys.exit('Backup authentication failed')
