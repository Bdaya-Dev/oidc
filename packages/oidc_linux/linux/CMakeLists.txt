cmake_minimum_required(VERSION 3.13)
set(PROJECT_NAME "oidc_linux")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

list(APPEND PLUGIN_SOURCES
  "oidc_linux_plugin.cc"
)

add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)

# In Flutter 3.50 and 3.51 the engine exports part of its own unwinder. A plugin
# that throws a C++ exception then ends the app, even if it catches it itself:
# https://github.com/flutter/flutter/issues/196402
# It works if the app loads libgcc_s before the engine. INTERFACE hands the
# option to the app, because Flutter links the app against every plugin.
# This can go once the oldest Flutter that `oidc` supports has the engine fix.
#
# CMake 3.13 ignores CMAKE_REQUIRED_LINK_OPTIONS, so there the check always
# passes.
include(CheckCXXSourceCompiles)
set(LIBGCC_FIRST "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
set(CMAKE_REQUIRED_LINK_OPTIONS "${LIBGCC_FIRST}")
check_cxx_source_compiles("int main() { return 0; }" OIDC_LINUX_LINKS_LIBGCC)
if(OIDC_LINUX_LINKS_LIBGCC)
  target_link_options(${PLUGIN_NAME} INTERFACE "${LIBGCC_FIRST}")
else()
  message(WARNING
    "oidc_linux: can't link libgcc_s. With Flutter 3.50 and 3.51 the app ends "
    "when a plugin throws a C++ exception, for example without a keyring. See "
    "https://github.com/flutter/flutter/issues/196402")
endif()
