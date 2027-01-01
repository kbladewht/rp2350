/*
 * The MIT License (MIT)
 *
 * Copyright (c) 2019 Ha Thach (tinyusb.org)
 *                    sekigon-gonnoc
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 *
 */

// This example runs both host and device concurrently. The USB host receive
// reports from HID device and print it out over USB Device CDC interface.
// For TinyUSB roothub port0 is native usb controller, roothub port1 is
// pico-pio-usb.

#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "hardware/clocks.h"
#include "hardware/watchdog.h"
#include "hardware/structs/watchdog.h"
#include "pico/stdlib.h"
#include "pico/multicore.h"
#include "pico/bootrom.h"
#include "pico/time.h"

#include "pio_usb.h"
#include "tusb.h"
#include "host/hcd.h"
#include "joystick_hid.h"
#include "rgb_led.h"

#if USB_PACKET_CAPTURE_DEBUG
#include "capture_cdc.h"
#include "usb_capture.h"
#define PICO_CDC_WRITE(...) ((void) 0)
#define PICO_CDC_WRITE_STR(...) ((void) 0)
#define PICO_CDC_WRITE_FLUSH() ((void) 0)
#else
#define PICO_CDC_WRITE(...) tud_cdc_write(__VA_ARGS__)
#define PICO_CDC_WRITE_STR(...) tud_cdc_write_str(__VA_ARGS__)
#define PICO_CDC_WRITE_FLUSH() tud_cdc_write_flush()
#endif

//--------------------------------------------------------------------+
// MACRO CONSTANT TYPEDEF PROTYPES
//--------------------------------------------------------------------+

// uncomment if you are using colemak layout
// #define KEYBOARD_COLEMAK

#ifdef KEYBOARD_COLEMAK
const uint8_t colemak[128] = {
  0  ,  0,  0,  0,  0,  0,  0, 22,
  9  , 23,  7,  0, 24, 17,  8, 12,
  0  , 14, 28, 51,  0, 19, 21, 10,
  15 ,  0,  0,  0, 13,  0,  0,  0,
  0  ,  0,  0,  0,  0,  0,  0,  0,
  0  ,  0,  0,  0,  0,  0,  0,  0,
  0  ,  0,  0, 18,  0,  0,  0,  0,
  0  ,  0,  0,  0,  0,  0,  0,  0,
  0  ,  0,  0,  0,  0,  0,  0,  0,
  0  ,  0,  0,  0,  0,  0,  0,  0
};
#endif

static uint8_t const keycode2ascii[128][2] =  { HID_KEYCODE_TO_ASCII };

static volatile uint32_t pio_usb_attach_events;
static volatile uint32_t pio_usb_remove_events;
static volatile uint8_t pio_usb_last_event_rhport;

#if PICO_RP2040 && defined(PICO_RP2040_STARTUP_SOFT_RESET)
static const uint32_t startup_soft_reset_magic = 0x52503230U;

static void prepare_startup_soft_reset(void)
{
  bool const is_test_reset =
      watchdog_caused_reboot() &&
      watchdog_hw->scratch[0] == startup_soft_reset_magic;

  if (is_test_reset) {
    watchdog_hw->scratch[0] = 0;
    return;
  }

  watchdog_hw->scratch[0] = startup_soft_reset_magic;
  watchdog_reboot(0, 0, 500);
}
#endif

/*------------- MAIN -------------*/

// core1: handle host events
void core1_main() {
  sleep_ms(10);

  // Use tuh_configure() to pass pio configuration to the host stack
  // Note: tuh_configure() must be called before
  pio_usb_configuration_t pio_cfg = PIO_USB_DEFAULT_CONFIG;
  tuh_configure(1, TUH_CFGID_RPI_PIO_USB_CONFIGURATION, &pio_cfg);

  // To run USB SOF interrupt in core1, init host stack for pio_usb (roothub
  // port1) on core1
  tuh_init(1);

#if USB_PACKET_CAPTURE_DEBUG
  usb_capture_init(&pio_cfg);
#endif

  uint32_t last_heartbeat_ms = 0;
  uint32_t last_host_status_ms = 0;
  uint32_t heartbeat_count = 0;
  uint32_t seen_attach_events = 0;
  uint32_t seen_remove_events = 0;
  uint32_t last_line_check_ms = 0;
  bool line_state_known = false;
  bool previous_connected = false;
  while (true) {
#if USB_PACKET_CAPTURE_DEBUG
    tuh_task_ext(1, false);
    usb_capture_task();
#else
    tuh_task(); // tinyusb host task
#endif

#if !USB_PACKET_CAPTURE_DEBUG
    if (pio_usb_attach_events != seen_attach_events) {
      seen_attach_events = pio_usb_attach_events;
      char message[64];
      int const length = snprintf(message, sizeof(message),
                                  "[PIO-USB] attach event on rhport %u\r\n",
                                  pio_usb_last_event_rhport);
      if (length > 0) PICO_CDC_WRITE(message, (uint32_t) length);
      PICO_CDC_WRITE_FLUSH();
    }
#endif
    if (pio_usb_remove_events != seen_remove_events) {
      seen_remove_events = pio_usb_remove_events;
      char message[64];
      int const length = snprintf(message, sizeof(message),
                                  "[PIO-USB] remove event on rhport %u\r\n",
                                  pio_usb_last_event_rhport);
      if (length > 0) PICO_CDC_WRITE(message, (uint32_t) length);
      PICO_CDC_WRITE_FLUSH();
    }

    uint32_t const now_ms = to_ms_since_boot(get_absolute_time());
    if (now_ms - last_line_check_ms >= 1000) {
      last_line_check_ms = now_ms;
      bool const connected = hcd_port_connect_status(1);
      if (!line_state_known || connected != previous_connected) {
        PICO_CDC_WRITE_STR(connected
                            ? "[PIO-USB] line state: connected\r\n"
                            : "[PIO-USB] line state: disconnected\r\n");
        PICO_CDC_WRITE_FLUSH();
        previous_connected = connected;
        line_state_known = true;
      }
    }

    if (!joystick_hid_descriptor_dump_active() &&
        tud_cdc_n_ready(0) && now_ms - last_heartbeat_ms >= 2000) {
      last_heartbeat_ms = now_ms;
      char heartbeat_message[48];
      snprintf(heartbeat_message, sizeof(heartbeat_message),
               "[heartbeat %lu] device alive\r\n",
               (unsigned long) ++heartbeat_count);
      PICO_CDC_WRITE_STR(heartbeat_message);
      PICO_CDC_WRITE_FLUSH();
    }

    if (!joystick_hid_descriptor_dump_active() &&
        tud_cdc_n_ready(0) && now_ms - last_host_status_ms >= 2000) {
      last_host_status_ms = now_ms;
      uint8_t const hid_count = tuh_hid_instance_count(1);
      uint8_t const protocol = hid_count ? tuh_hid_interface_protocol(1, 0) : 0xff;
      char message[128];
      int const length = snprintf(message, sizeof(message),
                                  "[HOST] conn=%u mounted=%u hid=%u proto=%u attach=%lu remove=%lu\r\n",
                                  (unsigned int) hcd_port_connect_status(1),
                                  (unsigned int) tuh_mounted(1),
                                  (unsigned int) hid_count,
                                  (unsigned int) protocol,
                                  (unsigned long) pio_usb_attach_events,
                                  (unsigned long) pio_usb_remove_events);
      if (length > 0) PICO_CDC_WRITE(message, (uint32_t) length);
      PICO_CDC_WRITE_FLUSH();
    }
  }
}

// core0: handle device events
int main(void) {
  // default 125MHz is not appropreate. Sysclock should be multiple of 12MHz.
  set_sys_clock_khz(120000, true);

  rgb_led_init();

  multicore_reset_core1();
  // all USB task run in core1
  multicore_launch_core1(core1_main);

  sleep_ms(100);
  // init device stack on native usb (roothub port0)
  tud_init(0);

#if PICO_RP2040 && defined(PICO_RP2040_STARTUP_SOFT_RESET)
  prepare_startup_soft_reset();
#endif

  while (true) {
#if USB_PACKET_CAPTURE_DEBUG
    tud_task_ext(1, false);
    capture_cdc_task();
#else
    tud_task(); // tinyusb device task
#endif
    joystick_hid_task();
    joystick_hid_dump_pending();
    rgb_led_task();
    PICO_CDC_WRITE_FLUSH();
  }

  return 0;
}

void tuh_event_hook_cb(uint8_t rhport, uint32_t eventid, bool in_isr)
{
  (void) in_isr;
  if (eventid == HCD_EVENT_DEVICE_ATTACH) {
    pio_usb_last_event_rhport = rhport;
    pio_usb_attach_events++;
  } else if (eventid == HCD_EVENT_DEVICE_REMOVE) {
    pio_usb_last_event_rhport = rhport;
    pio_usb_remove_events++;
  }
}

uint16_t tud_hid_get_report_cb(uint8_t instance, uint8_t report_id,
                               hid_report_type_t report_type, uint8_t* buffer,
                               uint16_t reqlen)
{
  (void) instance;
  (void) report_id;
  (void) report_type;
  (void) buffer;
  (void) reqlen;
  return 0;
}

void tud_hid_set_report_cb(uint8_t instance, uint8_t report_id,
                           hid_report_type_t report_type, uint8_t const* buffer,
                           uint16_t bufsize)
{
  (void) instance;
  (void) report_id;
  (void) report_type;
  (void) buffer;
  (void) bufsize;
}

//--------------------------------------------------------------------+
// Device CDC
//--------------------------------------------------------------------+

// Invoked when CDC interface received data from host
void tud_cdc_rx_cb(uint8_t itf)
{
#if USB_PACKET_CAPTURE_DEBUG
  (void) itf;
  capture_cdc_task();
  return;
#else
  static char command[8];
  static size_t command_length = 0;
  static bool command_overflow = false;

  char buf[64];
  uint32_t count = tud_cdc_read(buf, sizeof(buf));

  if (itf != 0) return;

  for (uint32_t i = 0; i < count; i++) {
    char const ch = buf[i];
    if (ch == '\r' || ch == '\n') {
      if (!command_overflow && command_length == 3 &&
          memcmp(command, "dfu", 3) == 0) {
        reset_usb_boot(0, 0);
      }
      command_length = 0;
      command_overflow = false;
    } else if (!command_overflow) {
      if (command_length < sizeof(command)) {
        command[command_length++] = ch;
      } else {
        command_length = 0;
        command_overflow = true;
      }
    }
  }
#endif
}

//--------------------------------------------------------------------+
// Host HID
//--------------------------------------------------------------------+

// Invoked when device with hid interface is mounted
// Report descriptor is also available for use. tuh_hid_parse_report_descriptor()
// can be used to parse common/simple enough descriptor.
// Note: if report descriptor length > CFG_TUH_ENUMERATION_BUFSIZE, it will be skipped
// therefore report_desc = NULL, desc_len = 0
void tuh_hid_mount_cb(uint8_t dev_addr, uint8_t instance, uint8_t const* desc_report, uint16_t desc_len)
{
  // Interface protocol (hid_interface_protocol_enum_t)
  const char* protocol_str[] = { "None", "Keyboard", "Mouse" };
  uint8_t const itf_protocol = tuh_hid_interface_protocol(dev_addr, instance);

  uint16_t vid, pid;
  tuh_vid_pid_get(dev_addr, &vid, &pid);

  char tempbuf[256];
  int count = sprintf(tempbuf, "[%04x:%04x][%u] HID Interface%u, Protocol = %s\r\n", vid, pid, dev_addr, instance, protocol_str[itf_protocol]);

  PICO_CDC_WRITE(tempbuf, count);
  PICO_CDC_WRITE_FLUSH();

  // Generic HID interfaces include many joysticks and gamepads.
  bool is_joystick = false;
  if (itf_protocol == HID_ITF_PROTOCOL_NONE) {
    is_joystick = joystick_hid_mount(dev_addr, instance, desc_report, desc_len);
  }

  // Receive reports from boot keyboards/mice and generic HID interfaces.
  // tuh_hid_report_received_cb() will be invoked when report is available
  if (itf_protocol == HID_ITF_PROTOCOL_KEYBOARD ||
      itf_protocol == HID_ITF_PROTOCOL_MOUSE ||
      itf_protocol == HID_ITF_PROTOCOL_NONE || is_joystick)
  {
    if ( !tuh_hid_receive_report(dev_addr, instance) )
    {
      PICO_CDC_WRITE_STR("Error: cannot request report\r\n");
    }
  }
}

// Invoked when device with hid interface is un-mounted
void tuh_hid_umount_cb(uint8_t dev_addr, uint8_t instance)
{
  joystick_hid_unmount(instance);

  char tempbuf[256];
  int count = sprintf(tempbuf, "[%u] HID Interface%u is unmounted\r\n", dev_addr, instance);
  PICO_CDC_WRITE(tempbuf, count);
  PICO_CDC_WRITE_FLUSH();

  if (tuh_hid_interface_protocol(dev_addr, instance) == HID_ITF_PROTOCOL_KEYBOARD &&
      tud_hid_n_ready(0)) {
    static uint8_t const released_keys[6] = { 0 };
    (void) tud_hid_n_keyboard_report(0, 0, 0, released_keys);
  }
}

void tuh_mount_cb(uint8_t dev_addr)
{
  uint16_t vid, pid;
  tuh_vid_pid_get(dev_addr, &vid, &pid);

  char message[64];
  int const length = snprintf(message, sizeof(message),
                              "[USB] Device %u mounted: %04x:%04x\r\n",
                              dev_addr, vid, pid);
  if (length > 0) {
    PICO_CDC_WRITE(message, (uint32_t) length);
    PICO_CDC_WRITE_FLUSH();
  }
}

// look up new key in previous keys
static inline bool find_key_in_report(hid_keyboard_report_t const *report, uint8_t keycode)
{
  for(uint8_t i=0; i<6; i++)
  {
    if (report->keycode[i] == keycode)  return true;
  }

  return false;
}


// convert hid keycode to ascii and print via usb device CDC (ignore non-printable)
static void process_kbd_report(uint8_t dev_addr, hid_keyboard_report_t const *report)
{
  (void) dev_addr;
  if (tud_hid_n_ready(0)) {
    (void) tud_hid_n_keyboard_report(0, 0, report->modifier, report->keycode);
  }

  static hid_keyboard_report_t prev_report = { 0, 0, {0} }; // previous report to check key released
  if (report->modifier & (uint8_t) ~prev_report.modifier) {
    rgb_led_request_blink();
  }

  bool flush = false;

  for(uint8_t i=0; i<6; i++)
  {
    uint8_t keycode = report->keycode[i];
    if ( keycode )
    {
      if ( find_key_in_report(&prev_report, keycode) )
      {
        // exist in previous report means the current key is holding
      }else
      {
        // not existed in previous report means the current key is pressed
        rgb_led_request_blink();

        // remap the key code for Colemak layout
        #ifdef KEYBOARD_COLEMAK
        uint8_t colemak_key_code = colemak[keycode];
        if (colemak_key_code != 0) keycode = colemak_key_code;
        #endif

        bool const is_shift = report->modifier & (KEYBOARD_MODIFIER_LEFTSHIFT | KEYBOARD_MODIFIER_RIGHTSHIFT);
        uint8_t ch = keycode2ascii[keycode][is_shift ? 1 : 0];

        if (ch)
        {
          if (ch == '\n') PICO_CDC_WRITE("\r", 1);
          PICO_CDC_WRITE(&ch, 1);
          flush = true;
        }
      }
    }
    // TODO example skips key released
  }

  if (flush) PICO_CDC_WRITE_FLUSH();

  prev_report = *report;
}

// send mouse report to usb device CDC
static void process_mouse_report(uint8_t dev_addr, hid_mouse_report_t const * report)
{
  //------------- button state  -------------//
  //uint8_t button_changed_mask = report->buttons ^ prev_report.buttons;
  char l = report->buttons & MOUSE_BUTTON_LEFT   ? 'L' : '-';
  char m = report->buttons & MOUSE_BUTTON_MIDDLE ? 'M' : '-';
  char r = report->buttons & MOUSE_BUTTON_RIGHT  ? 'R' : '-';

  char tempbuf[32];
  int count = sprintf(tempbuf, "[%u] %c%c%c %d %d %d\r\n", dev_addr, l, m, r, report->x, report->y, report->wheel);

  PICO_CDC_WRITE(tempbuf, count);
  PICO_CDC_WRITE_FLUSH();
}

// Invoked when received report from device via interrupt endpoint
void tuh_hid_report_received_cb(uint8_t dev_addr, uint8_t instance, uint8_t const* report, uint16_t len)
{
  uint8_t const itf_protocol = tuh_hid_interface_protocol(dev_addr, instance);

  switch(itf_protocol)
  {
    case HID_ITF_PROTOCOL_KEYBOARD:
      if (len >= sizeof(hid_keyboard_report_t)) {
        process_kbd_report(dev_addr, (hid_keyboard_report_t const*) report);
      }
    break;

    case HID_ITF_PROTOCOL_MOUSE:
      process_mouse_report(dev_addr, (hid_mouse_report_t const*) report );
    break;

    default:
      joystick_hid_process_report(dev_addr, instance, report, len);
    break;
  }

  // continue to request to receive report
  if ( !tuh_hid_receive_report(dev_addr, instance) )
  {
    PICO_CDC_WRITE_STR("Error: cannot request report\r\n");
  }
}