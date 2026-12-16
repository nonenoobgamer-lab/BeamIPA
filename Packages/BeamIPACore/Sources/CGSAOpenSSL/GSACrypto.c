#include "CGSAOpenSSL.h"

#include <openssl/bio.h>
#include <openssl/bn.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rand.h>
#include <openssl/sha.h>
#include <openssl/x509.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// RFC 5054 2048-bit SRP prime N (matches corecrypto ccsrp_gp_rfc5054_2048)
static const char *RFC5054_2048_N_HEX =
    "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050"
    "A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50"
    "E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B8"
    "55F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773B"
    "CA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748"
    "544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6"
    "AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6"
    "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73";

#define SRP_N_BYTES 256

struct BeamIPASRPContext {
    BIGNUM *N;
    BIGNUM *g;
    BIGNUM *a;
    uint8_t A_pad[SRP_N_BYTES];
    uint8_t M1[SHA256_DIGEST_LENGTH];
    uint8_t K[SHA256_DIGEST_LENGTH];
    bool has_session;
};

static bool pad_bn(const BIGNUM *bn, uint8_t *out, size_t len) {
    memset(out, 0, len);
    int n = BN_num_bytes(bn);
    if (n < 0 || (size_t)n > len) {
        return false;
    }
    BN_bn2bin(bn, out + (len - (size_t)n));
    return true;
}

static bool derive_hmac_key(
    const uint8_t *session_key,
    size_t session_key_len,
    const char *label,
    uint8_t out32[SHA256_DIGEST_LENGTH]
) {
    unsigned int out_len = 0;
    uint8_t *res = HMAC(
        EVP_sha256(),
        session_key,
        (int)session_key_len,
        (const uint8_t *)label,
        strlen(label),
        out32,
        &out_len
    );
    return res != NULL && out_len == SHA256_DIGEST_LENGTH;
}

BeamIPASRPContext *beamipa_srp_new(uint8_t *out_a, size_t *out_a_len) {
    if (!out_a || !out_a_len) return NULL;

    BeamIPASRPContext *ctx = calloc(1, sizeof(BeamIPASRPContext));
    if (!ctx) return NULL;

    BN_CTX *bn_ctx = BN_CTX_new();
    BIGNUM *A = BN_new();
    if (!bn_ctx || !A) {
        BN_CTX_free(bn_ctx);
        BN_free(A);
        beamipa_srp_free(ctx);
        return NULL;
    }

    if (BN_hex2bn(&ctx->N, RFC5054_2048_N_HEX) == 0) {
        BN_CTX_free(bn_ctx);
        BN_free(A);
        beamipa_srp_free(ctx);
        return NULL;
    }
    ctx->g = BN_new();
    ctx->a = BN_new();
    if (!ctx->g || !ctx->a || !BN_set_word(ctx->g, 2)) {
        BN_CTX_free(bn_ctx);
        BN_free(A);
        beamipa_srp_free(ctx);
        return NULL;
    }

    uint8_t rand_a[32];
    if (RAND_bytes(rand_a, sizeof(rand_a)) != 1 ||
        !BN_bin2bn(rand_a, sizeof(rand_a), ctx->a) ||
        !BN_mod_exp(A, ctx->g, ctx->a, ctx->N, bn_ctx) ||
        !pad_bn(A, ctx->A_pad, SRP_N_BYTES)) {
        OPENSSL_cleanse(rand_a, sizeof(rand_a));
        BN_CTX_free(bn_ctx);
        BN_free(A);
        beamipa_srp_free(ctx);
        return NULL;
    }

    OPENSSL_cleanse(rand_a, sizeof(rand_a));
    BN_CTX_free(bn_ctx);
    BN_free(A);

    memcpy(out_a, ctx->A_pad, SRP_N_BYTES);
    *out_a_len = SRP_N_BYTES;
    return ctx;
}

void beamipa_srp_free(BeamIPASRPContext *ctx) {
    if (!ctx) return;
    BN_free(ctx->N);
    BN_clear_free(ctx->a);
    BN_free(ctx->g);
    OPENSSL_cleanse(ctx->K, sizeof(ctx->K));
    OPENSSL_cleanse(ctx->M1, sizeof(ctx->M1));
    free(ctx);
}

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
) {
    if (!ctx || !username || !password || !salt || !server_b || !out_m1 || !out_session_key) {
        return false;
    }
    if (server_b_len == 0 || server_b_len > SRP_N_BYTES) {
        return false;
    }

    // 1. PBKDF2 password key (s2k: raw SHA256(password), s2k_fo: lowercase hex of SHA256(password))
    uint8_t pw_hash[SHA256_DIGEST_LENGTH];
    SHA256((const uint8_t *)password, strlen(password), pw_hash);

    char hex_pw[SHA256_DIGEST_LENGTH * 2];
    const uint8_t *ikm = pw_hash;
    size_t ikm_len = SHA256_DIGEST_LENGTH;
    if (!is_s2k) {
        static const char hex_chars[] = "0123456789abcdef";
        for (size_t i = 0; i < SHA256_DIGEST_LENGTH; i++) {
            hex_pw[i * 2] = hex_chars[(pw_hash[i] >> 4) & 0x0F];
            hex_pw[i * 2 + 1] = hex_chars[pw_hash[i] & 0x0F];
        }
        ikm = (const uint8_t *)hex_pw;
        ikm_len = sizeof(hex_pw);
    }

    uint8_t pw_key[SHA256_DIGEST_LENGTH];
    if (PKCS5_PBKDF2_HMAC(
            (const char *)ikm,
            (int)ikm_len,
            salt,
            (int)salt_len,
            (int)iterations,
            EVP_sha256(),
            SHA256_DIGEST_LENGTH,
            pw_key) != 1) {
        OPENSSL_cleanse(pw_hash, sizeof(pw_hash));
        OPENSSL_cleanse(hex_pw, sizeof(hex_pw));
        return false;
    }
    OPENSSL_cleanse(pw_hash, sizeof(pw_hash));
    OPENSSL_cleanse(hex_pw, sizeof(hex_pw));

    bool ok = false;
    BN_CTX *bn_ctx = BN_CTX_new();
    BIGNUM *B = BN_bin2bn(server_b, (int)server_b_len, NULL);
    BIGNUM *k = BN_new();
    BIGNUM *u = BN_new();
    BIGNUM *x = BN_new();
    BIGNUM *v = BN_new();
    BIGNUM *kv = BN_new();
    BIGNUM *base = BN_new();
    BIGNUM *ux = BN_new();
    BIGNUM *exp = BN_new();
    BIGNUM *S = BN_new();
    BIGNUM *b_mod = BN_new();

    if (!bn_ctx || !B || !k || !u || !x || !v || !kv || !base || !ux || !exp || !S || !b_mod) {
        goto cleanup;
    }

    // Reject B == 0 mod N
    if (!BN_nnmod(b_mod, B, ctx->N, bn_ctx) || BN_is_zero(b_mod)) {
        goto cleanup;
    }

    uint8_t N_pad[SRP_N_BYTES];
    uint8_t g_pad[SRP_N_BYTES];
    uint8_t B_pad[SRP_N_BYTES];
    if (!pad_bn(ctx->N, N_pad, SRP_N_BYTES) ||
        !pad_bn(ctx->g, g_pad, SRP_N_BYTES) ||
        !pad_bn(B, B_pad, SRP_N_BYTES)) {
        goto cleanup;
    }

    // k = H(PAD(N) || PAD(g))
    uint8_t k_buf[SHA256_DIGEST_LENGTH];
    EVP_MD_CTX *md = EVP_MD_CTX_new();
    if (!md) goto cleanup;
    unsigned int md_len = 0;
    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, N_pad, SRP_N_BYTES);
    EVP_DigestUpdate(md, g_pad, SRP_N_BYTES);
    EVP_DigestFinal_ex(md, k_buf, &md_len);
    BN_bin2bn(k_buf, SHA256_DIGEST_LENGTH, k);

    // u = H(PAD(A) || PAD(B))
    uint8_t u_buf[SHA256_DIGEST_LENGTH];
    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, ctx->A_pad, SRP_N_BYTES);
    EVP_DigestUpdate(md, B_pad, SRP_N_BYTES);
    EVP_DigestFinal_ex(md, u_buf, &md_len);
    BN_bin2bn(u_buf, SHA256_DIGEST_LENGTH, u);
    if (BN_is_zero(u)) {
        EVP_MD_CTX_free(md);
        goto cleanup;
    }

    // x = H(salt || H(":" || pw_key))  (noUsernameInX = true)
    uint8_t inner_x[SHA256_DIGEST_LENGTH];
    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, ":", 1);
    EVP_DigestUpdate(md, pw_key, SHA256_DIGEST_LENGTH);
    EVP_DigestFinal_ex(md, inner_x, &md_len);

    uint8_t x_buf[SHA256_DIGEST_LENGTH];
    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, salt, salt_len);
    EVP_DigestUpdate(md, inner_x, SHA256_DIGEST_LENGTH);
    EVP_DigestFinal_ex(md, x_buf, &md_len);
    BN_bin2bn(x_buf, SHA256_DIGEST_LENGTH, x);
    OPENSSL_cleanse(inner_x, sizeof(inner_x));
    OPENSSL_cleanse(x_buf, sizeof(x_buf));

    // v = g^x mod N; kv = (k * v) mod N; base = (B - kv) mod N
    if (!BN_mod_exp(v, ctx->g, x, ctx->N, bn_ctx) ||
        !BN_mod_mul(kv, k, v, ctx->N, bn_ctx) ||
        !BN_mod_sub(base, B, kv, ctx->N, bn_ctx) ||
        !BN_mul(ux, u, x, bn_ctx) ||
        !BN_add(exp, ctx->a, ux) ||
        !BN_mod_exp(S, base, exp, ctx->N, bn_ctx)) {
        EVP_MD_CTX_free(md);
        goto cleanup;
    }

    uint8_t S_pad[SRP_N_BYTES];
    if (!pad_bn(S, S_pad, SRP_N_BYTES)) {
        EVP_MD_CTX_free(md);
        goto cleanup;
    }
    SHA256(S_pad, SRP_N_BYTES, ctx->K);
    OPENSSL_cleanse(S_pad, sizeof(S_pad));

    // M1 = H( (H(PAD(N)) XOR H(PAD(g))) || H(username) || salt || PAD(A) || PAD(B) || K )
    uint8_t hn[SHA256_DIGEST_LENGTH];
    uint8_t hg[SHA256_DIGEST_LENGTH];
    uint8_t hu[SHA256_DIGEST_LENGTH];
    uint8_t hng[SHA256_DIGEST_LENGTH];
    SHA256(N_pad, SRP_N_BYTES, hn);
    SHA256(g_pad, SRP_N_BYTES, hg);
    for (size_t i = 0; i < SHA256_DIGEST_LENGTH; i++) {
        hng[i] = hn[i] ^ hg[i];
    }
    SHA256((const uint8_t *)username, strlen(username), hu);

    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, hng, SHA256_DIGEST_LENGTH);
    EVP_DigestUpdate(md, hu, SHA256_DIGEST_LENGTH);
    EVP_DigestUpdate(md, salt, salt_len);
    EVP_DigestUpdate(md, ctx->A_pad, SRP_N_BYTES);
    EVP_DigestUpdate(md, B_pad, SRP_N_BYTES);
    EVP_DigestUpdate(md, ctx->K, SHA256_DIGEST_LENGTH);
    EVP_DigestFinal_ex(md, ctx->M1, &md_len);
    EVP_MD_CTX_free(md);

    ctx->has_session = true;
    memcpy(out_m1, ctx->M1, SHA256_DIGEST_LENGTH);
    memcpy(out_session_key, ctx->K, SHA256_DIGEST_LENGTH);
    ok = true;

cleanup:
    OPENSSL_cleanse(pw_key, sizeof(pw_key));
    BN_CTX_free(bn_ctx);
    BN_free(B);
    BN_free(k);
    BN_free(u);
    BN_clear_free(x);
    BN_free(v);
    BN_free(kv);
    BN_free(base);
    BN_clear_free(ux);
    BN_clear_free(exp);
    BN_clear_free(S);
    BN_free(b_mod);
    return ok;
}

bool beamipa_srp_verify_m2(
    const BeamIPASRPContext *ctx,
    const uint8_t *m2,
    size_t m2_len
) {
    if (!ctx || !ctx->has_session || !m2 || m2_len != SHA256_DIGEST_LENGTH) {
        return false;
    }
    EVP_MD_CTX *md = EVP_MD_CTX_new();
    if (!md) return false;

    uint8_t expected[SHA256_DIGEST_LENGTH];
    unsigned int md_len = 0;
    EVP_DigestInit_ex(md, EVP_sha256(), NULL);
    EVP_DigestUpdate(md, ctx->A_pad, SRP_N_BYTES);
    EVP_DigestUpdate(md, ctx->M1, SHA256_DIGEST_LENGTH);
    EVP_DigestUpdate(md, ctx->K, SHA256_DIGEST_LENGTH);
    EVP_DigestFinal_ex(md, expected, &md_len);
    EVP_MD_CTX_free(md);

    bool match = CRYPTO_memcmp(expected, m2, SHA256_DIGEST_LENGTH) == 0;
    OPENSSL_cleanse(expected, sizeof(expected));
    return match;
}

bool beamipa_gsa_decrypt_spd(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *spd,
    size_t spd_len,
    uint8_t **out_plain,
    size_t *out_plain_len
) {
    if (!session_key || !spd || !out_plain || !out_plain_len || spd_len == 0) {
        return false;
    }
    uint8_t key[SHA256_DIGEST_LENGTH];
    uint8_t iv[SHA256_DIGEST_LENGTH];
    if (!derive_hmac_key(session_key, session_key_len, "extra data key:", key) ||
        !derive_hmac_key(session_key, session_key_len, "extra data iv:", iv)) {
        return false;
    }

    EVP_CIPHER_CTX *cctx = EVP_CIPHER_CTX_new();
    if (!cctx) return false;

    uint8_t *plain = malloc(spd_len + 16);
    if (!plain) {
        EVP_CIPHER_CTX_free(cctx);
        return false;
    }

    int len1 = 0, len2 = 0;
    bool ok = EVP_DecryptInit_ex(cctx, EVP_aes_256_cbc(), NULL, key, iv) == 1
        && EVP_DecryptUpdate(cctx, plain, &len1, spd, (int)spd_len) == 1
        && EVP_DecryptFinal_ex(cctx, plain + len1, &len2) == 1;

    OPENSSL_cleanse(key, sizeof(key));
    OPENSSL_cleanse(iv, sizeof(iv));
    EVP_CIPHER_CTX_free(cctx);

    if (!ok) {
        free(plain);
        return false;
    }
    *out_plain = plain;
    *out_plain_len = (size_t)(len1 + len2);
    return true;
}

bool beamipa_gsa_verify_np(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *transcript,
    size_t transcript_len,
    const uint8_t *np,
    size_t np_len
) {
    if (!session_key || !transcript || !np || np_len != SHA256_DIGEST_LENGTH) {
        return false;
    }
    uint8_t hmac_key[SHA256_DIGEST_LENGTH];
    if (!derive_hmac_key(session_key, session_key_len, "HMAC key:", hmac_key)) {
        return false;
    }
    uint8_t digest[SHA256_DIGEST_LENGTH];
    SHA256(transcript, transcript_len, digest);

    uint8_t expected[SHA256_DIGEST_LENGTH];
    unsigned int out_len = 0;
    bool ok = HMAC(
        EVP_sha256(),
        hmac_key,
        SHA256_DIGEST_LENGTH,
        digest,
        SHA256_DIGEST_LENGTH,
        expected,
        &out_len
    ) != NULL && out_len == SHA256_DIGEST_LENGTH
      && CRYPTO_memcmp(expected, np, SHA256_DIGEST_LENGTH) == 0;

    OPENSSL_cleanse(hmac_key, sizeof(hmac_key));
    OPENSSL_cleanse(expected, sizeof(expected));
    return ok;
}

bool beamipa_gsa_decrypt_apptoken(
    const uint8_t *session_key,
    size_t session_key_len,
    const uint8_t *encrypted,
    size_t encrypted_len,
    uint8_t **out_plain,
    size_t *out_plain_len
) {
    // Format: "XYZ" (3 bytes) || IV (16 bytes) || ciphertext || GCM tag (16 bytes)
    if (!session_key || !encrypted || !out_plain || !out_plain_len || encrypted_len < 35) {
        return false;
    }
    if (memcmp(encrypted, "XYZ", 3) != 0) {
        return false;
    }

    const uint8_t *aad = encrypted;
    const uint8_t *iv = encrypted + 3;
    const uint8_t *ciphertext = encrypted + 19;
    size_t ct_len = encrypted_len - 35;
    const uint8_t *tag = encrypted + 19 + ct_len;

    const EVP_CIPHER *cipher = (session_key_len == 16) ? EVP_aes_128_gcm() : EVP_aes_256_gcm();
    EVP_CIPHER_CTX *cctx = EVP_CIPHER_CTX_new();
    if (!cctx) return false;

    uint8_t *plain = malloc(ct_len + 16);
    if (!plain) {
        EVP_CIPHER_CTX_free(cctx);
        return false;
    }

    int len1 = 0, len2 = 0, aad_len = 0;
    bool ok = EVP_DecryptInit_ex(cctx, cipher, NULL, NULL, NULL) == 1
        && EVP_CIPHER_CTX_ctrl(cctx, EVP_CTRL_GCM_SET_IVLEN, 16, NULL) == 1
        && EVP_DecryptInit_ex(cctx, NULL, NULL, session_key, iv) == 1
        && EVP_DecryptUpdate(cctx, NULL, &aad_len, aad, 3) == 1
        && EVP_DecryptUpdate(cctx, plain, &len1, ciphertext, (int)ct_len) == 1
        && EVP_CIPHER_CTX_ctrl(cctx, EVP_CTRL_GCM_SET_TAG, 16, (void *)tag) == 1
        && EVP_DecryptFinal_ex(cctx, plain + len1, &len2) == 1;

    EVP_CIPHER_CTX_free(cctx);
    if (!ok) {
        free(plain);
        return false;
    }
    *out_plain = plain;
    *out_plain_len = (size_t)(len1 + len2);
    return true;
}

bool beamipa_gsa_apptokens_checksum(
    const uint8_t *session_key,
    size_t session_key_len,
    const char *adsid,
    const char *const *apps,
    size_t apps_count,
    uint8_t *out_checksum32
) {
    if (!session_key || !adsid || !apps || !out_checksum32) return false;
    EVP_MD_CTX *mctx = EVP_MD_CTX_new();
    EVP_PKEY *pkey = EVP_PKEY_new_mac_key(EVP_PKEY_HMAC, NULL, session_key, (int)session_key_len);
    if (!mctx || !pkey) {
        EVP_MD_CTX_free(mctx);
        EVP_PKEY_free(pkey);
        return false;
    }

    size_t out_len = SHA256_DIGEST_LENGTH;
    bool ok = EVP_DigestSignInit(mctx, NULL, EVP_sha256(), NULL, pkey) == 1
        && EVP_DigestSignUpdate(mctx, "apptokens", 9) == 1
        && EVP_DigestSignUpdate(mctx, adsid, strlen(adsid)) == 1;

    for (size_t i = 0; ok && i < apps_count; i++) {
        ok = EVP_DigestSignUpdate(mctx, apps[i], strlen(apps[i])) == 1;
    }
    if (ok) {
        ok = EVP_DigestSignFinal(mctx, out_checksum32, &out_len) == 1 && out_len == SHA256_DIGEST_LENGTH;
    }

    EVP_MD_CTX_free(mctx);
    EVP_PKEY_free(pkey);
    return ok;
}

bool beamipa_generate_csr(
    const char *common_name,
    uint8_t **out_csr_pem,
    size_t *out_csr_len,
    uint8_t **out_key_pem,
    size_t *out_key_len
) {
    if (!common_name || !out_csr_pem || !out_csr_len || !out_key_pem || !out_key_len) {
        return false;
    }

    EVP_PKEY *pkey = EVP_RSA_gen(2048);
    if (!pkey) return false;

    X509_REQ *req = X509_REQ_new();
    BIO *csr_bio = BIO_new(BIO_s_mem());
    BIO *key_bio = BIO_new(BIO_s_mem());
    if (!req || !csr_bio || !key_bio) {
        EVP_PKEY_free(pkey);
        X509_REQ_free(req);
        BIO_free_all(csr_bio);
        BIO_free_all(key_bio);
        return false;
    }

    bool ok = X509_REQ_set_version(req, 0) == 1;
    X509_NAME *subject = X509_REQ_get_subject_name(req);
    ok = ok
        && X509_NAME_add_entry_by_txt(subject, "C", MBSTRING_ASC, (const unsigned char *)"US", -1, -1, 0) == 1
        && X509_NAME_add_entry_by_txt(subject, "ST", MBSTRING_ASC, (const unsigned char *)"CA", -1, -1, 0) == 1
        && X509_NAME_add_entry_by_txt(subject, "L", MBSTRING_ASC, (const unsigned char *)"Cupertino", -1, -1, 0) == 1
        && X509_NAME_add_entry_by_txt(subject, "O", MBSTRING_ASC, (const unsigned char *)"BeamIPA", -1, -1, 0) == 1
        && X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC, (const unsigned char *)common_name, -1, -1, 0) == 1
        && X509_REQ_set_pubkey(req, pkey) == 1
        && X509_REQ_sign(req, pkey, EVP_sha256()) > 0
        && PEM_write_bio_X509_REQ(csr_bio, req) == 1
        && PEM_write_bio_PrivateKey(key_bio, pkey, NULL, NULL, 0, NULL, NULL) == 1;

    if (ok) {
        char *csr_ptr = NULL;
        long csr_sz = BIO_get_mem_data(csr_bio, &csr_ptr);
        char *key_ptr = NULL;
        long key_sz = BIO_get_mem_data(key_bio, &key_ptr);

        *out_csr_pem = malloc((size_t)csr_sz);
        *out_key_pem = malloc((size_t)key_sz);
        if (*out_csr_pem && *out_key_pem) {
            memcpy(*out_csr_pem, csr_ptr, (size_t)csr_sz);
            *out_csr_len = (size_t)csr_sz;
            memcpy(*out_key_pem, key_ptr, (size_t)key_sz);
            *out_key_len = (size_t)key_sz;
        } else {
            free(*out_csr_pem);
            free(*out_key_pem);
            *out_csr_pem = NULL;
            *out_key_pem = NULL;
            ok = false;
        }
    }

    EVP_PKEY_free(pkey);
    X509_REQ_free(req);
    BIO_free_all(csr_bio);
    BIO_free_all(key_bio);
    return ok;
}

bool beamipa_build_p12(
    const uint8_t *cert_bytes,
    size_t cert_len,
    const uint8_t *key_pem,
    size_t key_pem_len,
    const char *password,
    uint8_t **out_p12,
    size_t *out_p12_len,
    char **out_common_name
) {
    if (!cert_bytes || !key_pem || !out_p12 || !out_p12_len) return false;

    X509 *cert = NULL;
    if (cert_len >= 10 && memcmp(cert_bytes, "-----BEGIN", 10) == 0) {
        BIO *bio = BIO_new_mem_buf(cert_bytes, (int)cert_len);
        if (bio) {
            cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
            BIO_free(bio);
        }
    } else {
        const uint8_t *p = cert_bytes;
        cert = d2i_X509(NULL, &p, (long)cert_len);
    }

    BIO *key_bio = BIO_new_mem_buf(key_pem, (int)key_pem_len);
    EVP_PKEY *pkey = key_bio ? PEM_read_bio_PrivateKey(key_bio, NULL, NULL, NULL) : NULL;
    BIO_free(key_bio);

    if (!cert || !pkey) {
        X509_free(cert);
        EVP_PKEY_free(pkey);
        return false;
    }

    if (out_common_name) {
        *out_common_name = NULL;
        X509_NAME *subj = X509_get_subject_name(cert);
        int idx = X509_NAME_get_index_by_NID(subj, NID_commonName, -1);
        if (idx >= 0) {
            X509_NAME_ENTRY *entry = X509_NAME_get_entry(subj, idx);
            ASN1_STRING *asn1 = entry ? X509_NAME_ENTRY_get_data(entry) : NULL;
            if (asn1) {
                unsigned char *utf8 = NULL;
                int utf8_len = ASN1_STRING_to_UTF8(&utf8, asn1);
                if (utf8_len >= 0 && utf8) {
                    *out_common_name = malloc((size_t)utf8_len + 1);
                    if (*out_common_name) {
                        memcpy(*out_common_name, utf8, (size_t)utf8_len);
                        (*out_common_name)[utf8_len] = '\0';
                    }
                    OPENSSL_free(utf8);
                }
            }
        }
    }

    PKCS12 *p12 = PKCS12_create(password ? password : "", "BeamIPA", pkey, cert, NULL, 0, 0, 0, 0, 0);
    BIO *out_bio = p12 ? BIO_new(BIO_s_mem()) : NULL;
    bool ok = p12 && out_bio && i2d_PKCS12_bio(out_bio, p12) == 1;

    if (ok) {
        char *buf = NULL;
        long sz = BIO_get_mem_data(out_bio, &buf);
        *out_p12 = malloc((size_t)sz);
        if (*out_p12) {
            memcpy(*out_p12, buf, (size_t)sz);
            *out_p12_len = (size_t)sz;
        } else {
            ok = false;
        }
    }

    BIO_free_all(out_bio);
    PKCS12_free(p12);
    X509_free(cert);
    EVP_PKEY_free(pkey);
    return ok;
}

void beamipa_crypto_free(void *ptr) {
    free(ptr);
}
