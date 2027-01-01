#ifndef JOYSTICK_HID_H
#define JOYSTICK_HID_H

#include <stdbool.h>
#include <stdint.h>

bool joystick_hid_mount(uint8_t dev_addr, uint8_t instance,
                        uint8_t const* desc_report, uint16_t desc_len);
void joystick_hid_dump_pending(void);
bool joystick_hid_descriptor_dump_active(void);
void joystick_hid_task(void);
void joystick_hid_unmount(uint8_t instance);
void joystick_hid_process_report(uint8_t dev_addr, uint8_t instance,
                                 uint8_t const* report, uint16_t len);

#endif
