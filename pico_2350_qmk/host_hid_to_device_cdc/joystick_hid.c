#include <stdio.h>
#include <string.h>

#include "hardware/sync.h"
#include "tusb.h"

#include "joystick_hid.h"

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
typedef struct {
  int8_t x;
  int8_t y;
  int8_t z;
  int8_t rz;
  int8_t rx;
  uint8_t hat;
  uint16_t buttons;
} __attribute__((packed)) gamepad_passthrough_report_t;

static_assert(sizeof(gamepad_passthrough_report_t) == 8,
              "gamepad passthrough report must match the 8-byte source report");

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
  if (tud_hid_n_report(1, 75, &report, sizeof(report))) {
    pending_gamepad_report_ready = false;
  }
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
  char descriptor_message[768];
  int descriptor_used = snprintf(descriptor_message,
                                 sizeof(descriptor_message),
                                 "[HID] report descriptor %u bytes:",
                                 desc_len);
  for (uint16_t i = 0; i < desc_len &&
       descriptor_used > 0 &&
       (size_t) descriptor_used < sizeof(descriptor_message) - 4; i++) {
    int const written = snprintf(descriptor_message + descriptor_used,
                                 sizeof(descriptor_message) -
                                   (size_t) descriptor_used,
                                 " %02X", desc_report[i]);
    if (written < 0) break;
    descriptor_used += written;
  }
  if (descriptor_used > 0 &&
      (size_t) descriptor_used + 2 < sizeof(descriptor_message)) {
    descriptor_message[descriptor_used++] = '\r';
    descriptor_message[descriptor_used++] = '\n';
    JOYSTICK_CDC_WRITE(descriptor_message, (uint32_t) descriptor_used);
    JOYSTICK_CDC_WRITE_FLUSH();
  }
#endif

  tuh_hid_report_info_t report_info[8];
  uint8_t const report_count = tuh_hid_parse_report_descriptor(
    report_info, sizeof(report_info) / sizeof(report_info[0]),
    desc_report, desc_len);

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

  if (len == sizeof(gamepad_passthrough_report_t)) {
    gamepad_passthrough_report_t normalized = {0};
    memcpy(&normalized, report, sizeof(normalized));
    normalized.z = (int8_t) ((uint8_t) normalized.z - 130u);
    normalized.hat = normalized.hat == 0 || normalized.hat > 8
                       ? GAMEPAD_HAT_CENTERED
                       : normalized.hat;
    /* Source physical buttons 5/6 appear in source bits 0/1. Move them to
       HID buttons 5/6 (bit 4/5), not HID buttons 1/2. */
    normalized.buttons = (normalized.buttons & ~(uint16_t) 0x003fu) |
                         ((normalized.buttons & 0x0003u) << 4);
    pending_gamepad_report = normalized;
    __dmb();
    pending_gamepad_report_ready = true;

    if (!last_logged_gamepad_report_valid ||
        memcmp(&normalized, &last_logged_gamepad_report,
               sizeof(normalized)) != 0) {
      char message[96];
      int const length = snprintf(message, sizeof(message),
                                  "[joystick %u:%u] %02X %02X %02X %02X %02X "
                                  "%02X %02X %02X\r\n",
                                  dev_addr, instance,
                                  (uint8_t) normalized.x,
                                  (uint8_t) normalized.y,
                                  (uint8_t) normalized.z,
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
