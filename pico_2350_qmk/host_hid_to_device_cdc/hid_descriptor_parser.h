#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef struct {
  uint8_t report_id;
  uint8_t size;
  uint16_t bitpos;
  int32_t logical_minimum;
  int32_t logical_maximum;
  bool is_array;
  bool is_relative;
} hid_usage_def_t;

typedef struct {
  hid_usage_def_t usage;
  bool valid;
} hid_usage_lookup_t;

void hid_descriptor_parser_init(void);
bool hid_descriptor_parse(uint8_t const *descriptor, uint16_t length);
hid_usage_lookup_t hid_descriptor_find_usage(uint32_t usage);
uint32_t hid_descriptor_report_size(uint8_t report_id);
uint32_t hid_descriptor_read_usage(uint8_t const *report, uint16_t length,
                                   hid_usage_def_t const *usage);
