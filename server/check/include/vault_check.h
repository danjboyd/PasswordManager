/* The server's checks. One call: a request in CBOR goes in, an answer in CBOR
 * comes out. The shapes are in server/check/src/lib.rs, beside each function.
 *
 * Nothing here keeps state, blocks or aborts, and any thread may call it. */
#ifndef VAULT_CHECK_H
#define VAULT_CHECK_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
  VS_VALID = 1,    /* Is this well-formed CBOR in our strict form? */
  VS_PERSON = 2,   /* Check a person's statements and say who they are. */
  VS_INSPECT = 3,  /* What must be looked up before VS_APPEND? */
  VS_APPEND = 4,   /* Check items and number them. */
  VS_HASH = 5,     /* SHA-512/256 of the input itself. */
  VS_JOIN = 6,     /* Check a signature on an invitation. */
  VS_SESSION = 7,  /* Check a signature on a session challenge. */
  VS_QR = 8        /* Draw text as a QR code. */
} VSCheckKind;

typedef enum {
  VS_OK = 0,
  VS_MALFORMED = 1,
  VS_FORGED = 2,
  VS_NOT_ALLOWED = 3,
  VS_CHAIN = 4,
  VS_LOG_HASH = 5,
  VS_KEY_NUMBER = 6,
  VS_INTERNAL = 7
} VSVerdict;

/* On VS_OK, *out holds *out_len bytes to give to vs_free. Otherwise it's NULL. */
int32_t vs_check(int32_t kind, const uint8_t *in, size_t in_len, uint8_t **out,
                 size_t *out_len);
void vs_free(uint8_t *out, size_t out_len);

#endif
