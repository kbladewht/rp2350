#include "pico/time.h"
#include "pio_usb_ll.h"

uint32_t pio_usb_host_get_frame_number(void) {
  return to_ms_since_boot(get_absolute_time());
}

bool pio_usb_host_endpoint_abort_transfer(uint8_t root_idx,
                                          uint8_t device_address,
                                          uint8_t endpoint_address) {
  bool const is_control = (endpoint_address & 0x7f) == 0;

  for (int i = 0; i < PIO_USB_EP_POOL_CNT; i++) {
    endpoint_t *ep = PIO_USB_ENDPOINT(i);
    bool const endpoint_matches =
        ep->ep_num == endpoint_address ||
        (is_control && (ep->ep_num & 0x7f) == 0);

    if (ep->size == 0 || ep->root_idx != root_idx ||
        ep->dev_addr != device_address || !endpoint_matches ||
        !ep->has_transfer) {
      continue;
    }

    ep->has_transfer = false;
    ep->app_buf = NULL;
    ep->total_len = 0;
    ep->actual_len = 0;
    return true;
  }

  return false;
}
