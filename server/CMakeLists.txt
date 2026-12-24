cmake_minimum_required(VERSION 3.22)
project(server VERSION 1.0 LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(OpenSSL 3 REQUIRED)
find_package(CURL 7.68 REQUIRED)
find_package(SQLite3 3.24 REQUIRED)
if(NOT TARGET SQLite3::SQLite3)
  add_library(SQLite3::SQLite3 ALIAS SQLite::SQLite3)
endif()
include(FetchContent)
if(POLICY CMP0135)
  cmake_policy(SET CMP0135 NEW)
endif()
# The same archives can be supplied offline to build the Linux release.
set(CLIP_ARCHIVES "" CACHE PATH "Directory containing the pinned dependency archives")
set(hv_url https://codeload.github.com/ithewei/libhv/tar.gz/71770e04becaa149e0ef8ffc4d3900c5466ddddb)
set(json_url https://codeload.github.com/nlohmann/json/tar.gz/refs/tags/v3.12.0)
if(CLIP_ARCHIVES)
  set(hv_url "${CLIP_ARCHIVES}/libhv-1.3.4.tar.gz")
  set(json_url "${CLIP_ARCHIVES}/json-3.12.0.tar.gz")
endif()
set(BUILD_SHARED OFF)
set(BUILD_STATIC ON)
set(BUILD_EXAMPLES OFF)
set(WITH_HTTP OFF)
set(WITH_HTTP_CLIENT OFF)
set(WITH_HTTP_SERVER OFF)
set(WITH_EVPP OFF)
set(WITH_OPENSSL ON)
FetchContent_Declare(libhv URL "${hv_url}"
  URL_HASH SHA256=326291f181798503915e8ee39448a2e61f577df026a98682edb9f29ecc9c17ab)
set(JSON_BuildTests OFF CACHE INTERNAL "")
FetchContent_Declare(json URL "${json_url}"
  URL_HASH SHA256=4b92eb0c06d10683f7447ce9406cb97cd4b453be18d7279320f7b2f025c10187)
FetchContent_MakeAvailable(libhv json)

# Use the same libopus sources as Clip, with no encoder programs or tests.
function(clip_opus)
  set(BUILD_TESTING OFF)
  set(OPUS_BUILD_TESTING OFF)
  set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF)
  set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF)
  add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../lib/opus/opus" opus EXCLUDE_FROM_ALL)
endfunction()
clip_opus()

# QR codes are rendered locally. No browser requests to a third-party QR service.
set(qr_url https://codeload.github.com/nayuki/QR-Code-generator/tar.gz/refs/tags/v1.8.0)
if(CLIP_ARCHIVES)
  set(qr_url "${CLIP_ARCHIVES}/qr-1.8.0.tar.gz")
endif()
FetchContent_Declare(qrcode URL "${qr_url}"
  URL_HASH SHA256=2ec0a4d33d6f521c942eeaf473d42d5fe139abcfa57d2beffe10c5cf7d34ae60)
FetchContent_MakeAvailable(qrcode)
add_library(clip_qr STATIC "${qrcode_SOURCE_DIR}/cpp/qrcodegen.cpp")
target_include_directories(clip_qr PUBLIC "${qrcode_SOURCE_DIR}/cpp")
# Reuse libhv's parser on the same event loop as the binary Clip protocol.
add_library(clip_http STATIC "${libhv_SOURCE_DIR}/http/http_parser.c")
target_include_directories(clip_http PUBLIC "${libhv_SOURCE_DIR}/http" "${libhv_SOURCE_DIR}")

find_package(Threads REQUIRED)
add_library(clip_core STATIC
  common/common.cc
  control/store.cc
  mcp/oauth.cc mcp/recordings.cc mcp/http.cc mcp/browser.cc mcp/rpc.cc
  storage/database.cc storage/files.cc storage/marks.cc
  firmware/firmware.cc
  ingest/archive.cc ingest/live.cc ingest/protocol.cc
  playback/audio.cc playback/decoder.cc playback/upload.cc)
target_include_directories(clip_core PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(clip_core PUBLIC Threads::Threads clip_qr clip_http opus SQLite3::SQLite3 OpenSSL::Crypto nlohmann_json::nlohmann_json)
target_compile_options(clip_core PRIVATE -Wall -Wextra -Wpedantic)
add_library(clip_network STATIC network/network.cc network/phone.cc network/tcp_tls.cc
  certificates/identity.cc certificates/acme.cc certificates/renewal.cc)
target_link_libraries(clip_network PUBLIC clip_core hv_static OpenSSL::SSL CURL::libcurl)
target_compile_options(clip_network PRIVATE -Wall -Wextra)
add_executable(server main/main.cc)
target_link_libraries(server PRIVATE clip_network)
target_compile_options(server PRIVATE -Wall -Wextra)

include(CTest)
if(BUILD_TESTING)
  find_package(Python3 3.10 REQUIRED COMPONENTS Interpreter)
  foreach(module IN ITEMS storage/recording_list mcp/oauth mcp/recordings control/store ingest/protocol firmware/firmware playback/audio)
    get_filename_component(name "${module}" NAME)
    add_executable(${name}_test ${module}_test.cc)
    target_link_libraries(${name}_test PRIVATE clip_core)
    add_test(NAME ${name} COMMAND ${name}_test)
  endforeach()
  add_test(NAME wire COMMAND ${CMAKE_COMMAND} -E env
    CLIP_SERVER_BIN=$<TARGET_FILE:server> ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test_wire.py -v)
  add_executable(renewal_test certificates/renewal_test.cc)
  target_link_libraries(renewal_test PRIVATE clip_network)
  add_test(NAME renewal COMMAND ${CMAKE_COMMAND} -E env
    CLIP_RENEWAL_BIN=$<TARGET_FILE:renewal_test> ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test_renewal.py -v)
  set_tests_properties(renewal PROPERTIES TIMEOUT 120)
endif()
