
cmake_minimum_required(VERSION 3.13)

if (NOT DEFINED ENV{PICO_SDK_PATH})
  message(FATAL_ERROR "PICO_SDK_PATH must point to the Raspberry Pi Pico SDK")
endif ()

include("$ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake")

project(pio_usb)

pico_sdk_init()

set(PICO_PIO_USB_DIR "${CMAKE_CURRENT_LIST_DIR}/../waveshare/RP2350-USB-A/RP2350-USB-A")
add_subdirectory("${PICO_PIO_USB_DIR}" pico_pio_usb)

add_subdirectory(usb_device)
add_subdirectory(host_hid_to_device_cdc)
