"""Prints the Argon2id value that core/crypto-use/tests/argon2id.hex must hold."""
from argon2.low_level import Type, hash_secret_raw

print(hash_secret_raw(b"invented passphrase", b"0123456789abcdef",
                      time_cost=3, memory_cost=65536, parallelism=4,
                      hash_len=32, type=Type.ID).hex())
