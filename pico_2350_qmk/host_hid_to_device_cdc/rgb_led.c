#include <stdbool.h>
#include <stdint.h>

#include "hardware/pio.h"
#include "pico/critical_section.h"
#include "pico/time.h"

#include "rgb_led.h"

#if PICO_RP2040
void rgb_led_init(void) {}
void rgb_led_request_blink(void) {}
void rgb_led_task(void) {}
#else
#include "ws2812.pio.h"

#define RGB_LED_PIN 16
#define RGB_LED_PIO pio2
#define RGB_LED_SM 0
#define RGB_LED_BLINK_MS 100

typedef struct {
  uint8_t red;
  uint8_t green;
  uint8_t blue;
} rgb_color_t;

static const rgb_color_t blink_colors[] = {
  { 32, 0, 0 },
  { 0, 32, 0 },
  { 0, 0, 32 },
};

static critical_section_t request_lock;
static bool initialized;
static bool blink_pending;
static bool led_on;
static uint8_t next_color;
static uint32_t off_deadline_ms;
static uint offset;

static void put_rgb(uint8_t red, uint8_t green, uint8_t blue)
{
  uint32_t const pixel_grb = ((uint32_t) green << 16) |
                             ((uint32_t) red << 8) | blue;
  pio_sm_put_blocking(RGB_LED_PIO, RGB_LED_SM, pixel_grb << 8u);
}

void rgb_led_init(void)
{
  critical_section_init(&request_lock);
  pio_sm_claim(RGB_LED_PIO, RGB_LED_SM);
  offset = pio_add_program(RGB_LED_PIO, &ws2812_program);
  ws2812_program_init(RGB_LED_PIO, RGB_LED_SM, offset, RGB_LED_PIN, 800000, true);
  put_rgb(0, 0, 0);
  initialized = true;
}

void rgb_led_request_blink(void)
{
  if (!initialized) {
    return;
  }

  critical_section_enter_blocking(&request_lock);
  blink_pending = true;
  critical_section_exit(&request_lock);
}

void rgb_led_task(void)
{
  if (!initialized) {
    return;
  }

  critical_section_enter_blocking(&request_lock);
  bool const should_blink = blink_pending;
  blink_pending = false;
  critical_section_exit(&request_lock);

  uint32_t const now_ms = to_ms_since_boot(get_absolute_time());
  if (should_blink) {
    rgb_color_t const color = blink_colors[next_color];
    next_color = (uint8_t) ((next_color + 1) % (sizeof(blink_colors) / sizeof(blink_colors[0])));
    put_rgb(color.red, color.green, color.blue);
    led_on = true;
    off_deadline_ms = now_ms + RGB_LED_BLINK_MS;
  } else if (led_on && (int32_t) (now_ms - off_deadline_ms) >= 0) {
    put_rgb(0, 0, 0);
    led_on = false;
  }
}
#endif
