#include <stdio.h>
#include <string.h>

#include "hardware/sync.h"
#include "pico/time.h"
#include "tusb.h"

#include "joystick_hid.h"
#include "hid_descriptor_parser.h"

#if USB_PACKET_CAPTURE_DEBUG
#define JOYSTICK_CDC_WRITE(...) ((void) 0)
#define JOYSTICK_CDC_WRITE_STR(...) ((void) 0)
#define JOYSTICK_CDC_WRITE_FLUSH() ((void) 0)
#else
#define JOYSTICK_CDC_WRITE(...) tud_cdc_write(__VA_ARGS__)
#define JOYSTICK_CDC_WRITE_STR(...) tud_cdc_write_str(__VA_ARGS__)
#define JOYSTICK_CDC_WRITE_FLUSH() tud_cdc_write_flush()
#endif

typedef struct {
  bool mounted;
  bool is_joystick;
} joystick_interface_t;

static joystick_interface_t joystick_interfaces[CFG_TUH_HID];
static volatile uint8_t pending_descriptor[CFG_TUH_ENUMERATION_BUFSIZE];
static volatile uint16_t pending_descriptor_len;
static volatile uint32_t pending_descriptor_dump_ms;
static volatile uint8_t pending_descriptor_dumps;
typedef struct {
  uint8_t x;
  uint8_t y;
  uint8_t z;
  uint8_t rz;
  uint8_t rx;
  uint8_t hat;
  uint16_t buttons;
} __attribute__((packed)) gamepad_passthrough_report_t;

static_assert(sizeof(gamepad_passthrough_report_t) == 8,
              "gamepad passthrough report must match the 7-byte native payload");

static gamepad_passthrough_report_t pending_gamepad_report;
static volatile bool pending_gamepad_report_ready;
static gamepad_passthrough_report_t last_logged_gamepad_report;
static bool last_logged_gamepad_report_valid;

void joystick_hid_task(void)
{
  if (!pending_gamepad_report_ready || !tud_hid_n_ready(1)) {
    return;
  }

  gamepad_passthrough_report_t report;
  memcpy(&report, &pending_gamepad_report, sizeof(report));
  __dmb();
  if (tud_hid_n_report(1, 0, &report, sizeof(report))) {
    pending_gamepad_report_ready = false;
  }
}

void joystick_hid_dump_pending(void)
{
  if (!pending_descriptor_dumps ||
      (int32_t)(to_ms_since_boot(get_absolute_time()) -
                pending_descriptor_dump_ms) < 0) {
    return;
  }

  char line[96];
  int const header_len = snprintf(line, sizeof(line),
                                  "[HID] report descriptor %u bytes:\r\n",
                                  pending_descriptor_len);
  if (header_len > 0) {
    JOYSTICK_CDC_WRITE(line, (uint32_t) header_len);
    JOYSTICK_CDC_WRITE_FLUSH();
  }

  for (uint16_t offset = 0; offset < pending_descriptor_len; offset += 8) {
    const uint16_t count = pending_descriptor_len - offset > 8
                             ? 8 : pending_descriptor_len - offset;
    int used = snprintf(line, sizeof(line),
                        "[HID] desc %03u-%03u:",
                        offset, offset + count - 1);
    for (uint16_t i = 0; i < count && used > 0; i++) {
      int const written = snprintf(line + used, sizeof(line) - (size_t) used,
                                   " %02X", pending_descriptor[offset + i]);
      if (written < 0) break;
      used += written;
    }
    if (used > 0 && (size_t) used + 2 < sizeof(line)) {
      line[used++] = '\r';
      line[used++] = '\n';
      JOYSTICK_CDC_WRITE(line, (uint32_t) used);
      JOYSTICK_CDC_WRITE_FLUSH();
    }
    sleep_ms(10);
  }

  pending_descriptor_dumps--;
  pending_descriptor_dump_ms = to_ms_since_boot(get_absolute_time()) + 5000;
  if (!pending_descriptor_dumps) pending_descriptor_len = 0;
}

bool joystick_hid_descriptor_dump_active(void)
{
  return pending_descriptor_dumps != 0;
}

static const char* joystick_usage_name(uint8_t usage)
{
  switch (usage) {
    case HID_USAGE_DESKTOP_JOYSTICK: return "Joystick";
    case HID_USAGE_DESKTOP_GAMEPAD: return "Gamepad";
    case HID_USAGE_DESKTOP_MULTI_AXIS_CONTROLLER: return "Multi-axis controller";
    default: return "Unknown";
  }
}

static bool is_joystick_usage(uint8_t usage)
{
  return usage == HID_USAGE_DESKTOP_JOYSTICK ||
         usage == HID_USAGE_DESKTOP_GAMEPAD ||
         usage == HID_USAGE_DESKTOP_MULTI_AXIS_CONTROLLER;
}

bool joystick_hid_mount(uint8_t dev_addr, uint8_t instance,
                        uint8_t const* desc_report, uint16_t desc_len)
{
  if (instance >= CFG_TUH_HID) {
    return false;
  }

  joystick_interfaces[instance] = (joystick_interface_t) { 0 };
  joystick_interfaces[instance].mounted = true;
  if (!desc_report || !desc_len) {
    char const* const message =
      "[HID] Report descriptor unavailable; raw reports will be logged\r\n";
    JOYSTICK_CDC_WRITE_STR(message);
    JOYSTICK_CDC_WRITE_FLUSH();
    return false;
  }

#if !USB_PACKET_CAPTURE_DEBUG
  pending_descriptor_len = desc_len > sizeof(pending_descriptor)
                             ? sizeof(pending_descriptor) : desc_len;
  memcpy((void *) pending_descriptor, desc_report, pending_descriptor_len);
  pending_descriptor_dumps = 2;
  pending_descriptor_dump_ms = to_ms_since_boot(get_absolute_time()) + 5000;
#endif

  tuh_hid_report_info_t report_info[8];
  uint8_t const report_count = tuh_hid_parse_report_descriptor(
    report_info, sizeof(report_info) / sizeof(report_info[0]),
    desc_report, desc_len);
  hid_descriptor_parse(desc_report, desc_len);

  uint8_t joystick_usage = 0;
  for (uint8_t i = 0; i < report_count; i++) {
    if (report_info[i].usage_page == HID_USAGE_PAGE_DESKTOP &&
        is_joystick_usage(report_info[i].usage)) {
      joystick_usage = report_info[i].usage;
      break;
    }
  }

  if (!joystick_usage) {
    char message[112];
    int length = snprintf(message, sizeof(message),
                          "[HID] Not classified as joystick; collections=%u, descriptor=%u bytes\r\n",
                          report_count, desc_len);
    if (length > 0) {
      JOYSTICK_CDC_WRITE(message, (uint32_t) length);
      JOYSTICK_CDC_WRITE_FLUSH();
    }

    for (uint8_t i = 0; i < report_count; i++) {
      int const usage_length = snprintf(message, sizeof(message),
                                        "[HID] Usage page=0x%04x usage=0x%02x\r\n",
                                        report_info[i].usage_page, report_info[i].usage);
      if (usage_length > 0) {
        JOYSTICK_CDC_WRITE(message, (uint32_t) usage_length);
      }
    }
    JOYSTICK_CDC_WRITE_FLUSH();
    return false;
  }

  joystick_interfaces[instance].is_joystick = true;

  char message[96];
  int const length = snprintf(message, sizeof(message),
                              "[%u:%u] %s HID detected, descriptor collections=%u\r\n",
                              dev_addr, instance, joystick_usage_name(joystick_usage),
                              report_count);
  if (length > 0) {
    JOYSTICK_CDC_WRITE(message, (uint32_t) length);
    JOYSTICK_CDC_WRITE_FLUSH();
  }

  return true;
}

void joystick_hid_unmount(uint8_t instance)
{
  if (instance < CFG_TUH_HID) {
    joystick_interfaces[instance] = (joystick_interface_t) { 0 };
  }
}

void joystick_hid_process_report(uint8_t dev_addr, uint8_t instance,
                                 uint8_t const* report, uint16_t len)
{
  (void) dev_addr;
  if (instance >= CFG_TUH_HID || !joystick_interfaces[instance].mounted) {
    return;
  }

  if (len >= 8) {
    gamepad_passthrough_report_t normalized = {0};
    hid_usage_lookup_t x = hid_descriptor_find_usage(0x00010030);
    hid_usage_lookup_t y = hid_descriptor_find_usage(0x00010031);
    hid_usage_lookup_t z = hid_descriptor_find_usage(0x00010032);
    hid_usage_lookup_t rz = hid_descriptor_find_usage(0x00010035);
    hid_usage_lookup_t rx = hid_descriptor_find_usage(0x00010033);
    hid_usage_lookup_t hat = hid_descriptor_find_usage(0x00010039);
    uint16_t report_offset = 0;
    if (len > 0 && x.valid && x.usage.report_id != 0 &&
        report[0] == x.usage.report_id) report_offset = 1;

    if (x.valid) normalized.x = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &x.usage);
    if (y.valid) normalized.y = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &y.usage);
    if (z.valid) normalized.z = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &z.usage);
    if (rz.valid) normalized.rz = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &rz.usage);
    if (rx.valid) normalized.rx = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &rx.usage);
    if (hat.valid) normalized.hat = (uint8_t) hid_descriptor_read_usage(
      report + report_offset, len - report_offset, &hat.usage);

    for (uint16_t button = 1; button <= 16; button++) {
      hid_usage_lookup_t usage =
        hid_descriptor_find_usage(0x00090000 | button);
      if (usage.valid &&
          hid_descriptor_read_usage(report + report_offset,
                                    len - report_offset, &usage.usage)) {
        normalized.buttons |= (uint16_t) 1 << (button - 1);
      }
    }
    normalized.hat = normalized.hat == 0 || normalized.hat > 8
                       ? GAMEPAD_HAT_CENTERED
                       : normalized.hat;
    if (normalized.rz == 0 && normalized.rx == 0 &&
        normalized.hat == 0 &&
        normalized.buttons == 0 &&
        ((normalized.x == 0 &&
          (normalized.y == 0x83 || normalized.y == 0x84 ||
           normalized.y == 0x85)) ||
         (normalized.x == 0x7F &&
          (normalized.y == 0x7E || normalized.y == 0x7F ||
           normalized.y == 0x80 || normalized.y == 0x81 ||
           normalized.y == 0x82 || normalized.y == 0x83 ||
           normalized.y == 0x84 || normalized.y == 0x85 ||
           normalized.y == 0x87)))) {
      return;
    }

    pending_gamepad_report = normalized;
    __dmb();
    pending_gamepad_report_ready = true;

    if (!last_logged_gamepad_report_valid ||
        memcmp(&normalized, &last_logged_gamepad_report,
               sizeof(normalized)) != 0) {
      char message[96];
      int const length = snprintf(message, sizeof(message),
                                  "[joystick %u:%u] %02X %02X %02X %02X "
                                  "%02X %02X %02X\r\n",
                                  dev_addr, instance,
                                  (uint8_t) normalized.x,
                                  (uint8_t) normalized.y,
                                  (uint8_t) normalized.rz,
                                  (uint8_t) normalized.rx,
                                  normalized.hat,
                                  (uint8_t) normalized.buttons,
                                  (uint8_t) (normalized.buttons >> 8));
      if (length > 0) {
        JOYSTICK_CDC_WRITE(message, (uint32_t) length);
        JOYSTICK_CDC_WRITE_FLUSH();
      }
      last_logged_gamepad_report = normalized;
      last_logged_gamepad_report_valid = true;
    }
  }

}
