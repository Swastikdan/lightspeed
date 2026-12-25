#pragma once
#include <stddef.h>
#include <stdint.h>

uint64_t ls_block_size(uint64_t size);
int32_t ls_plan(uint64_t size, uint64_t partial, const uint8_t *source, size_t source_len,
                const uint8_t *saved, size_t saved_len, uint8_t *reuse, size_t capacity);
uint8_t ls_segment(uint32_t index, uint32_t count, double fraction, double usb_share);
uint32_t ls_approval_code(uint32_t material);
uint8_t ls_portable_path(const uint8_t *bytes, size_t length);
uint32_t ls_phone_code(const uint8_t *input, size_t length);
uint8_t ls_response_valid(int32_t length);
size_t ls_phone_frame(const char *op, const char *token, const char *path, const char *to,
                      uint64_t offset, uint64_t count, uint8_t *output, size_t capacity);
uint8_t ls_receipt(const uint8_t *sender, const uint8_t *json, size_t length, uint8_t *output);
uint8_t ls_nearby_ipv4(uint32_t address);
uint64_t ls_sync_key(const uint8_t *sender, const uint8_t *rule);

// Lane 1 is USB. Release only after all callers finish.
typedef struct { uint64_t offset, length, completed, wired, chunks, total; } LSProgress;
enum { LS_STATUS = 0, LS_CLAIM = 1, LS_COMPLETE = 2, LS_RETRY = 3 };
void *ls_schedule_new(uint64_t size, uint8_t hybrid, const uint8_t *mask, size_t length);
uint8_t ls_schedule(const void *handle, uint32_t lane, uint8_t operation, LSProgress *out);
void ls_schedule_free(void *handle);

void *ls_hash_new(void);
void ls_hash_update(void *context, const uint8_t *data, size_t count);
void ls_hash_finish(void *context, uint8_t *out32);
void ls_hash_free(void *context);
uint8_t ls_save_job(const char *path, const uint8_t *data, size_t count);

// A paired phone accepts one request at a time. INT32_MIN indicates link loss.
void *ls_tls_open(const char *host, const char *pin, uint32_t timeout_ms);
int32_t ls_tls_request(const void *phone, const uint8_t *frame, size_t n,
                       const uint8_t *data, size_t length, uint32_t timeout_ms);
uint8_t ls_tls_body(const void *phone, uint8_t *out, size_t n);
void ls_tls_cancel(const void *phone);
void ls_tls_free(void *phone);

// Nearby requires TLS 1.3 and a certificate from both peers.
void *ls_peer_new(const uint8_t *cert, size_t n, const uint8_t *key, size_t k, const uint8_t *pin64);
enum { LS_FEED = 0, LS_DRAIN = 1, LS_READ = 2, LS_WRITE = 3, LS_IDENTITY = 4 };
int32_t ls_peer_io(void *session, uint32_t operation, uint8_t *buffer, size_t length);
void ls_peer_free(void *session);

uint32_t ls_queue_delay(uint8_t sync, uint8_t known, uint8_t matches, uint64_t elapsed_ms);
uint8_t ls_nearby_frame(uint64_t length, uint32_t limit);
uint8_t ls_peer_returned(uint8_t changed_address, uint64_t elapsed_ms);

// The mask is one byte per current entry, in source order. Pass NULL for validation only.
int64_t ls_nearby_plan(const uint8_t *offer, size_t length, const uint8_t *previous,
                       size_t previous_length, uint8_t *mask, size_t capacity);
// Discovery record layout: 64 ASCII ID bytes, 1 query flag, then UTF-8 display name.
size_t ls_beacon(uint8_t encode, const uint8_t *input, size_t length, uint8_t *out, size_t capacity);
uint32_t ls_frame_header(uint8_t *header, uint32_t length, uint32_t limit);
// Call under the host's rule lock. 1 = persisted, 0 = stale, -1 = invalid or I/O failure.
int32_t ls_sync_update(const char *path, const uint8_t *peer64, const uint8_t *offer,
                       size_t length, uint8_t confirmed);
