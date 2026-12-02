cmake_minimum_required(VERSION 3.13)

if (NOT DEFINED ENV{PICO_SDK_PATH})
  message(FATAL_ERROR "PICO_SDK_PATH must point to the Raspberry Pi Pico SDK")
endif ()

include("$ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake")

project(usb_device_test C CXX ASM)

pico_sdk_init()

set(PIO_USB_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../waveshare/RP2350-USB-A/RP2350-USB-A")
set(USB_DEVICE_SOURCE "${PIO_USB_ROOT}/examples/usb_device/usb_device.c")

add_subdirectory("${PIO_USB_ROOT}" pico_pio_usb)

configure_file(
  "${USB_DEVICE_SOURCE}"
  "${CMAKE_CURRENT_BINARY_DIR}/usb_device.c"
  COPYONLY
)

add_executable(usb_device "${CMAKE_CURRENT_BINARY_DIR}/usb_device.c")

pico_enable_stdio_usb(usb_device 1)

target_link_libraries(usb_device PRIVATE pico_stdlib pico_multicore pico_pio_usb)
target_link_options(usb_device PRIVATE -Xlinker --print-memory-usage)
target_compile_options(usb_device PRIVATE -Wall -Wextra)

pico_add_extra_outputs(usb_device)
