cmake_minimum_required(VERSION 3.16)

project(Patchbay CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_OSX_DEPLOYMENT_TARGET "14.4")

set(DRIVER_NAME "Patchbay")
set(DRIVER_VERSION "0.5.4")
set(DRIVER_IDENTIFIER "local.patchbay.driver")
set(DRIVER_UID "7C1B8E52-3F0A-4D6B-9A41-5E2D8C7F1A90")
set(DRIVER_ENTRYPOINT "PatchbayEntryPoint")

set(LIBASPL_SOURCE_DIR "" CACHE PATH "Path to a libASPL v3.1.2 checkout")
if(LIBASPL_SOURCE_DIR STREQUAL "")
  message(FATAL_ERROR "Pass -DLIBASPL_SOURCE_DIR=<path>; scripts/build.sh does this")
endif()

include(ExternalProject)
ExternalProject_Add(libASPL_ext
  SOURCE_DIR ${LIBASPL_SOURCE_DIR}
  BINARY_DIR ${CMAKE_CURRENT_BINARY_DIR}/libASPL-build
  INSTALL_DIR ${CMAKE_CURRENT_BINARY_DIR}/libASPL-prefix
  CMAKE_ARGS -DCMAKE_INSTALL_PREFIX=<INSTALL_DIR> -DCMAKE_BUILD_TYPE=Release
             -DCMAKE_OSX_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET} -Wno-author
  BUILD_BYPRODUCTS ${CMAKE_CURRENT_BINARY_DIR}/libASPL-prefix/lib/libASPL.a
  LOG_CONFIGURE YES
  LOG_BUILD YES
  LOG_INSTALL YES
)

add_library(${DRIVER_NAME} MODULE src/Driver.cpp)
add_dependencies(${DRIVER_NAME} libASPL_ext)
target_include_directories(${DRIVER_NAME}
  PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/libASPL-prefix/include)
target_compile_options(${DRIVER_NAME} PRIVATE -fblocks -Wall -Wextra -Wno-unused-parameter)
target_link_libraries(${DRIVER_NAME} PRIVATE
  ${CMAKE_CURRENT_BINARY_DIR}/libASPL-prefix/lib/libASPL.a
  "-framework CoreFoundation"
  "-framework CoreAudio")

set_target_properties(${DRIVER_NAME} PROPERTIES
  OUTPUT_NAME "${DRIVER_NAME}"
  BUNDLE true
  BUNDLE_EXTENSION "driver"
  PREFIX ""
  SUFFIX ""
  MACOSX_BUNDLE ON
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
  MACOSX_BUNDLE_BUNDLE_NAME "${DRIVER_NAME}"
  MACOSX_BUNDLE_BUNDLE_VERSION "${DRIVER_VERSION}"
  MACOSX_BUNDLE_GUI_IDENTIFIER "${DRIVER_IDENTIFIER}"
  MACOSX_BUNDLE_SHORT_VERSION_STRING "${DRIVER_VERSION}"
)

add_custom_command(TARGET ${DRIVER_NAME} POST_BUILD
  COMMENT "Ad-hoc signing ${DRIVER_NAME}.driver"
  VERBATIM
  COMMAND codesign --force -s - "${CMAKE_CURRENT_BINARY_DIR}/${DRIVER_NAME}.driver")

add_executable(ring-buffer-test tests/RingBufferTest.cpp)
add_executable(device-list-test tests/DeviceListTest.cpp)
