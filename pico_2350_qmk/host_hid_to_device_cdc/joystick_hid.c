#include <stdio.h>

#include "pico/time.h"
#include "tusb.h"

#include "joystick_hid.h"

typedef struct {
  bool mounted;
  bool is_joystick;
  uint32_t last_report_log_ms;
} joystick_interface_t;

static joystick_interface_t joystick_interfaces[CFG_TUH_HID];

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
    tud_cdc_write_str(message);
    tud_cdc_write_flush();
    return false;
  }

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
      tud_cdc_write(message, (uint32_t) length);
      tud_cdc_write_flush();
    }

    for (uint8_t i = 0; i < report_count; i++) {
      int const usage_length = snprintf(message, sizeof(message),
                                        "[HID] Usage page=0x%04x usage=0x%02x\r\n",
                                        report_info[i].usage_page, report_info[i].usage);
      if (usage_length > 0) {
        tud_cdc_write(message, (uint32_t) usage_length);
      }
    }
    tud_cdc_write_flush();
    return false;
  }

  joystick_interfaces[instance].is_joystick = true;

  char message[96];
  int const length = snprintf(message, sizeof(message),
                              "[%u:%u] %s HID detected, descriptor collections=%u\r\n",
                              dev_addr, instance, joystick_usage_name(joystick_usage),
                              report_count);
  if (length > 0) {
    tud_cdc_write(message, (uint32_t) length);
    tud_cdc_write_flush();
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
  if (instance >= CFG_TUH_HID || !joystick_interfaces[instance].mounted) {
    return;
  }

  uint32_t const now_ms = to_ms_since_boot(get_absolute_time());
  if (now_ms - joystick_interfaces[instance].last_report_log_ms < 250) {
    return;
  }
  joystick_interfaces[instance].last_report_log_ms = now_ms;

  char message[256];
  char const* const device_type = joystick_interfaces[instance].is_joystick
                                    ? "joystick" : "HID";
  int used = snprintf(message, sizeof(message), "[%s %u:%u] ",
                      device_type, dev_addr, instance);
  for (uint16_t i = 0; i < len && used > 0 &&
       (size_t) used < sizeof(message) - 5; i++) {
    int const written = snprintf(message + used, sizeof(message) - (size_t) used,
                                 "%02X%s", report[i], i + 1 < len ? " " : "");
    if (written < 0) {
      return;
    }
    used += written;
  }

  if (used > 0 && (size_t) used + 2 < sizeof(message)) {
    message[used++] = '\r';
    message[used++] = '\n';
    tud_cdc_write(message, (uint32_t) used);
    tud_cdc_write_flush();
  }
}
