#ifndef CGSA_OPENSSL_H
#define CGSA_OPENSSL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BeamIPASRPContext BeamIPASRPContext;

/// Creates a new RFC 5054 2048-bit SRP-6a client context and generates 256-byte public A.
BeamIPASRPContext *beamipa_srp_new(uint8_t *out_a, size_t *out_a_len);

/// Frees an SRP context.
void beamipa_srp_free(BeamIPASRPContext *ctx);

/// Computes PBKDF2-HMAC-SHA256 + SRP-6a (noUsernameInX=true) challenge M1 (32 bytes) and session key K (32 bytes).
bool beamipa_srp_process_challenge(
    BeamIPASRPContext *ctx,
    const char *username,
    const char *password,
    bool is_s2k,
    const uint8_t *salt,
    size_t salt_len,
    uint32_t iterations,
    const uint8_t *server_b,
    size_t server_b_len,
    uint8_t *out_m1,
    uint8_t *out_session_key
);

/// Verifies server M2 proof (32 bytes) against H(PAD(A) || M1 || K).
bool beamipa_srp_verify_m2(
    const BeamIPASRPContext *ctx,
    const uint8_t *m2,
    size_t m2_len
);

/// Decrypts GrandSlam `spd` payload using AES-256-CBC with HMAC-SHA256(K, "extra data key:") & "extra data iv:".
bool beamipa_gsa_decrypt_spd(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *spd,
    size_t spd_len,
    uint8_t **out_plain,
    size_t *out_plain_len
);

/// Verifies GrandSlam `np` HMAC-SHA256 over the negotiated-protocol transcript.
bool beamipa_gsa_verify_np(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *transcript,
    size_t transcript_len,
    const uint8_t *np,
    size_t np_len
);

/// Decrypts GrandSlam `et` apptoken blob ("XYZ" || 16-byte IV || ciphertext || 16-byte GCM tag).
bool beamipa_gsa_decrypt_apptoken(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *encrypted,
    size_t encrypted_len,
    uint8_t **out_plain,
    size_t *out_plain_len
);

/// Computes HMAC-SHA256(sk, "apptokens" || adsid || app0 || ...).
bool beamipa_gsa_apptokens_checksum(
    const uint8_t *session_key,
    size_t session_key_len,
    const char *adsid,
    const char *const *apps,
    size_t apps_count,
    uint8_t *out_checksum32
);

/// Generates a 2048-bit RSA keypair and PEM CSR suitable for Apple Developer CSR submission.
bool beamipa_generate_csr(
    const char *common_name,
    uint8_t **out_csr_pem,
    size_t *out_csr_len,
    uint8_t **out_key_pem,
    size_t *out_key_len
);

/// Builds PKCS#12 (.p12) bytes from an Apple certificate (DER or PEM) and private key PEM,
/// and optionally extracts the certificate Common Name (for SignerIdentity matching).
bool beamipa_build_p12(
    const uint8_t *cert_bytes,
    size_t cert_len,
    const uint8_t *key_pem,
    size_t key_pem_len,
    const char *password,
    uint8_t **out_p12,
    size_t *out_p12_len,
    char **out_common_name
);

void beamipa_crypto_free(void *ptr);

#ifdef __cplusplus
}
#endif

#endif
