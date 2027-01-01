#include "hid_descriptor_parser.h"

#include <limits.h>
#include <string.h>

#define HID_MAX_USAGES 32
#define HID_USAGE_DESKTOP_PAGE 0x00010000

typedef struct {
  uint32_t usage;
  hid_usage_def_t def;
  bool used;
} parsed_usage_t;

static parsed_usage_t parsed_usages[HID_MAX_USAGES];
static uint8_t parsed_usage_count;
static uint8_t report_sizes[256];

void hid_descriptor_parser_init(void)
{
  memset(parsed_usages, 0, sizeof(parsed_usages));
  memset(report_sizes, 0, sizeof(report_sizes));
  parsed_usage_count = 0;
}

static uint32_t read_item(uint8_t const *descriptor, uint16_t length,
                          uint16_t *offset, uint8_t *item_size)
{
  if (*offset >= length) return 0;

  uint8_t prefix = descriptor[(*offset)++];
  uint8_t size = prefix & 0x03;
  if (size == 3) size = 4;
  *item_size = size;

  uint32_t value = 0;
  for (uint8_t i = 0; i < size && *offset < length; i++) {
    value |= (uint32_t) descriptor[(*offset)++] << (i * 8);
  }
  return value;
}

static void store_usage(uint32_t usage, uint8_t report_id,
                        uint16_t bitpos, uint8_t size, bool is_relative,
                        int32_t logical_minimum, int32_t logical_maximum,
                        bool is_array)
{
  if (parsed_usage_count >= HID_MAX_USAGES) return;

  parsed_usages[parsed_usage_count].usage = usage;
  parsed_usages[parsed_usage_count].def = (hid_usage_def_t){
    .report_id = report_id,
    .size = size,
    .bitpos = bitpos,
    .logical_minimum = logical_minimum,
    .logical_maximum = logical_maximum,
    .is_array = is_array,
    .is_relative = is_relative,
  };
  parsed_usages[parsed_usage_count].used = true;
  parsed_usage_count++;
}

bool hid_descriptor_parse(uint8_t const *descriptor, uint16_t length)
{
  hid_descriptor_parser_init();
  if (!descriptor || length == 0) return false;

  uint16_t offset = 0;
  uint8_t report_id = 0;
  uint8_t usage_page = 0;
  uint8_t report_size = 0;
  uint8_t report_count = 0;
  uint32_t usages[16];
  uint8_t usage_count = 0;
  uint32_t usage_minimum = 0;
  uint32_t usage_maximum = 0;
  int32_t logical_minimum = 0;
  int32_t logical_maximum = 0;
  uint16_t bitpos = 0;

  while (offset < length) {
    uint8_t item_size = 0;
    uint8_t item = descriptor[offset] & 0xfc;
    uint32_t value = read_item(descriptor, length, &offset, &item_size);

    switch (item) {
      case 0x04:
        usage_page = (uint8_t) value;
        break;
      case 0x14:
        logical_minimum = (int32_t) value;
        if (item_size && (logical_minimum & (1 << (item_size * 8 - 1)))) {
          logical_minimum |= INT32_MIN << (item_size * 8);
        }
        break;
      case 0x24:
        logical_maximum = (int32_t) value;
        break;
      case 0x74:
        report_size = (uint8_t) value;
        break;
      case 0x94:
        report_count = (uint8_t) value;
        break;
      case 0x84:
        report_id = (uint8_t) value;
        break;
      case 0x08:
        if (usage_count < 16) {
          usages[usage_count++] =
            item_size <= 2 ? ((uint32_t) usage_page << 16) | value : value;
        }
        break;
      case 0x18:
        usage_minimum = item_size <= 2
                          ? ((uint32_t) usage_page << 16) | value : value;
        break;
      case 0x28:
        usage_maximum = item_size <= 2
                          ? ((uint32_t) usage_page << 16) | value : value;
        break;
      case 0x80:
      case 0x90:
      case 0xb0: {
        bool relative = (value & 0x04) != 0;
        bool array = (value & 0x03) == 0;
        bool constant = (value & 0x03) == 1;
        if (!constant) {
          if (usage_minimum && usage_maximum) {
            for (uint8_t i = 0; i < report_count; i++) {
              uint32_t usage = usage_minimum + i;
              if (usage > usage_maximum) break;
              store_usage(usage, report_id, bitpos, report_size, relative,
                          logical_minimum, logical_maximum, array);
              bitpos += report_size;
            }
          } else {
            for (uint8_t i = 0; i < report_count && i < usage_count; i++) {
              store_usage(usages[i], report_id, bitpos, report_size, relative,
                          logical_minimum, logical_maximum, array);
              bitpos += report_size;
            }
          }
        } else {
          bitpos += report_size * report_count;
        }
        usage_count = 0;
        usage_minimum = 0;
        usage_maximum = 0;
        report_sizes[report_id] = (uint8_t) ((bitpos + 7) / 8);
        break;
      }
      default:
        break;
    }
  }

  return parsed_usage_count != 0;
}

hid_usage_lookup_t hid_descriptor_find_usage(uint32_t usage)
{
  for (uint8_t i = 0; i < parsed_usage_count; i++) {
    if (parsed_usages[i].used && parsed_usages[i].usage == usage) {
      return (hid_usage_lookup_t){ .usage = parsed_usages[i].def, .valid = true };
    }
  }
  return (hid_usage_lookup_t){0};
}

uint32_t hid_descriptor_report_size(uint8_t report_id)
{
  return report_sizes[report_id];
}

uint32_t hid_descriptor_read_usage(uint8_t const *report, uint16_t length,
                                   hid_usage_def_t const *usage)
{
  if (!report || !usage || usage->bitpos / 8 >= length) return 0;

  uint32_t value = 0;
  for (uint8_t i = 0; i < usage->size && usage->bitpos / 8 + i / 8 < length; i++) {
    uint16_t bitpos = usage->bitpos + i;
    value |= ((uint32_t)((report[bitpos / 8] >> (bitpos % 8)) & 1)) << i;
  }
  return value;
}
