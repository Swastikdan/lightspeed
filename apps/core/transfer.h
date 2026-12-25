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
