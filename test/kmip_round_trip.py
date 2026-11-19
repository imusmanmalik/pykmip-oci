#!/usr/bin/env python3
import argparse
import os
import ssl
import sys

from kmip.core import enums
from kmip.pie.client import ProxyKmipClient
from kmip.pie.exceptions import KmipOperationFailure

# Exactly two AES blocks, so PKCS5 must add a full padding block.
MESSAGE = b"pykmip-oci round trip plaintext!"
KEY_BYTES = 32
CBC_PARAMETERS = {
    "cryptographic_algorithm": enums.CryptographicAlgorithm.AES,
    "block_cipher_mode": enums.BlockCipherMode.CBC,
    "padding_method": enums.PaddingMethod.PKCS5,
}


def step(message):
    print(message, flush=True)


def fail(message):
    sys.exit("FAIL " + message)


def create_key(client):
    return client.create(
        enums.CryptographicAlgorithm.AES,
        256,
        cryptographic_usage_mask=[
            enums.CryptographicUsageMask.ENCRYPT,
            enums.CryptographicUsageMask.DECRYPT,
        ],
    )


def get_key(client, uid):
    key_bytes = client.get(uid).value
    if len(key_bytes) != KEY_BYTES:
        fail("get %s returned %d bytes, want %d" % (uid, len(key_bytes), KEY_BYTES))
    step("get ok uid=%s bytes=%d" % (uid, len(key_bytes)))


def round_trip(client, keep):
    uid = create_key(client)
    step("create ok uid=%s" % uid)
    get_key(client, uid)

    # The server encrypts only with a key in the Active state.
    client.activate(uid)
    step("activate ok")

    iv = os.urandom(16)
    ciphertext, _ = client.encrypt(
        MESSAGE, uid=uid, cryptographic_parameters=CBC_PARAMETERS, iv_counter_nonce=iv
    )
    if ciphertext == MESSAGE or len(ciphertext) != len(MESSAGE) + 16:
        fail("encrypt returned %d bytes" % len(ciphertext))
    step("encrypt ok bytes=%d" % len(ciphertext))

    plaintext = client.decrypt(
        ciphertext, uid=uid, cryptographic_parameters=CBC_PARAMETERS, iv_counter_nonce=iv
    )
    if plaintext != MESSAGE:
        fail("decrypt did not return the message")
    step("decrypt ok")

    if keep:
        return uid

    # The server refuses to destroy an Active key.
    client.revoke(enums.RevocationReasonCode.CESSATION_OF_OPERATION, uid)
    step("revoke ok")
    client.destroy(uid)
    step("destroy ok")

    try:
        client.get(uid)
    except KmipOperationFailure as error:
        if error.reason != enums.ResultReason.ITEM_NOT_FOUND:
            raise
        step("get after destroy fails ok")
    else:
        fail("get after destroy returned a key")
    return uid


def expect_refused(client):
    try:
        client.open()
        create_key(client)
    except ConnectionRefusedError:
        # No listener is a broken test setup, not a server that rejects the client.
        raise
    except (ssl.SSLError, ConnectionError) as error:
        step("refused ok with %s, %s" % (type(error).__name__, error))
    except KmipOperationFailure as error:
        # The server checks the clientAuth EKU after the handshake and answers with this reason.
        if error.reason != enums.ResultReason.AUTHENTICATION_NOT_SUCCESSFUL:
            raise
        step("refused ok with %s" % error.reason.name)
    else:
        fail("the server accepted the client")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", required=True, type=int)
    parser.add_argument("--cert")
    parser.add_argument("--key")
    parser.add_argument("--ca", required=True)
    parser.add_argument("--repeat", type=int, default=1)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--expect-refused", action="store_true")
    mode.add_argument("--keep", action="store_true")
    mode.add_argument("--get-uid", metavar="UID")
    args = parser.parse_args()

    # A missing file must fail here, because --expect-refused would count it as a refusal.
    for path in (args.cert, args.key, args.ca):
        if path is not None:
            open(path).close()

    client = ProxyKmipClient(
        hostname=args.host,
        port=args.port,
        cert=args.cert,
        key=args.key,
        ca=args.ca,
        config_file=os.devnull,
        kmip_version=enums.KMIPVersion.KMIP_1_2,
    )

    if args.expect_refused:
        expect_refused(client)
        return

    with client:
        if args.get_uid:
            get_key(client, args.get_uid)
            return
        for _ in range(args.repeat):
            uid = round_trip(client, args.keep)
    step("round trip ok count=%d" % args.repeat)
    if args.keep:
        step("uid=%s" % uid)


if __name__ == "__main__":
    main()
