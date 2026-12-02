#pragma once

#include <stdbool.h>
#include <stdint.h>

uint32_t pio_usb_host_get_frame_number(void);
bool pio_usb_host_endpoint_abort_transfer(uint8_t root_idx,
                                          uint8_t device_address,
                                          uint8_t endpoint_address);
