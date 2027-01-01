set(target_name usb_device)
add_executable(${target_name})

set(host_source_dir "${CMAKE_CURRENT_LIST_DIR}/../host_hid_to_device_cdc")
set(capture_source_dir "${CMAKE_CURRENT_LIST_DIR}/../../waveshare/RP2350-USB-A/RP2350-USB-A/examples/host_hid_to_device_cdc")
set(pio_usb_source_dir "${CMAKE_CURRENT_LIST_DIR}/../../waveshare/RP2350-USB-A/RP2350-USB-A/src")
set(pio_usb_dcd "${PICO_TINYUSB_PATH}/src/portable/raspberrypi/pio_usb/dcd_pio_usb.c")
set(pio_usb_hcd "${PICO_TINYUSB_PATH}/src/portable/raspberrypi/pio_usb/hcd_pio_usb.c")
set(ws2812_pio "${CMAKE_CURRENT_LIST_DIR}/../../waveshare/RP2350-USB-A-RGB/RP2350-USB-A-RGB/C/ws2812.pio")
option(PICO_RP2040_STARTUP_SOFT_RESET "Run one RP2040 startup soft reset for USB testing" OFF)
option(USB_PACKET_CAPTURE_DEBUG "Enable raw PIO-USB packet capture over CDC" OFF)

if(USB_PACKET_CAPTURE_DEBUG)
  target_compile_definitions(${target_name} PRIVATE USB_PACKET_CAPTURE_DEBUG=1)
  target_sources(${target_name} PRIVATE
    "${capture_source_dir}/capture_cdc.c"
    "${pio_usb_source_dir}/usb_capture.c"
  )
endif()

# Native USB is the CDC device for logs; PIO-USB is the HID host.
target_sources(${target_name} PRIVATE
  "${host_source_dir}/host_hid_to_device_cdc.c"
  "${host_source_dir}/joystick_hid.c"
  "${host_source_dir}/hid_descriptor_parser.c"
  "${host_source_dir}/rgb_led.c"
  "${host_source_dir}/usb_descriptors.c"
  "${pio_usb_dcd}"
  "${pio_usb_hcd}"
)

pico_generate_pio_header(${target_name} "${ws2812_pio}")

target_compile_definitions(${target_name} PRIVATE PIO_USB_USE_TINYUSB)
if(PICO_PLATFORM STREQUAL "rp2040")
  target_compile_definitions(${target_name} PRIVATE
    PICO_RP2040_USB_DEVICE_ENUMERATION_FIX=1
  )
  if(PICO_RP2040_STARTUP_SOFT_RESET)
    target_compile_definitions(${target_name} PRIVATE
      PICO_RP2040_STARTUP_SOFT_RESET=1
    )
  endif()
endif()
target_include_directories(${target_name} PRIVATE
  "${host_source_dir}"
  "${capture_source_dir}"
)
target_link_libraries(${target_name} PRIVATE pico_stdlib pico_pio_usb hardware_pio tinyusb_device tinyusb_host)

target_link_options(${target_name} PRIVATE -Xlinker --print-memory-usage)
target_compile_options(${target_name} PRIVATE -Wall -Wextra)
pico_add_extra_outputs(${target_name})

