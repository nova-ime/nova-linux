cmake_minimum_required(VERSION 3.25)
project(nova-linux VERSION 1.0.6.3 LANGUAGES C CXX)

include(CTest)
find_package(Fcitx5Core 5.1.12 REQUIRED)
find_package(Fcitx5Config REQUIRED)
find_package(Fcitx5ModuleNotifications REQUIRED)
find_package(Fontconfig REQUIRED)
find_package(yaml-cpp REQUIRED)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
# Keep __FILE__ diagnostics in distributed binaries relative to the source tree.
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    add_compile_options("$<$<CONFIG:Release>:-ffile-prefix-map=${CMAKE_SOURCE_DIR}=.>")
endif()
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Build the private dependencies statically" FORCE)
set(BUILD_TEST OFF CACHE BOOL "Skip librime's own test suite" FORCE)
set(ENABLE_LOGGING OFF CACHE BOOL "Build librime without the optional glog dependency" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "Use the ggml CPU thread pool")
set(GGML_NATIVE OFF CACHE BOOL "Use baseline build flags in ggml")
set(GGML_LLAMAFILE ON CACHE BOOL "Enable ggml's optimized CPU kernels")
set(GGML_BUILD_TESTS OFF CACHE BOOL "Skip ggml's own test suite")
set(GGML_BUILD_EXAMPLES OFF CACHE BOOL "Skip ggml examples")
set(GGML_BACKEND_DL OFF CACHE BOOL "Compile the CPU backend into ggml")

set(NOVA_DEPS "${CMAKE_SOURCE_DIR}/.deps" CACHE PATH "Directory containing the pinned upstream sources")
set(NOVA_LM_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/nova-lm")
set(NOVA_UI "${CMAKE_CURRENT_SOURCE_DIR}/nova-ui")

add_subdirectory("${NOVA_DEPS}/ggml" ggml EXCLUDE_FROM_ALL)

# Keep the static CPU backend intact. Only the optional loadable module
# links libvulkan, and it is built against exactly the same ggml revision.
option(NOVA_VULKAN "Build the optional offline sentence model Vulkan backend" OFF)
if(NOVA_VULKAN)
    block()
        find_package(SPIRV-Headers CONFIG REQUIRED)
        set(GGML_BACKEND_DL ON)
        set(GGML_BACKEND_DIR lib/nova-lm)
        set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/lib/nova-lm")
        get_target_property(GGML_VERSION ggml-base VERSION)
        get_target_property(GGML_VERSION_MAJOR ggml-base SOVERSION)
        add_subdirectory("${NOVA_DEPS}/ggml/src/ggml-vulkan" nova-vulkan)
        target_compile_definitions(ggml-vulkan PRIVATE GGML_BACKEND_SHARED GGML_BACKEND_BUILD)
        target_link_libraries(ggml-vulkan PRIVATE SPIRV-Headers::SPIRV-Headers)
        target_link_options(ggml-vulkan PRIVATE "LINKER:--exclude-libs,ALL" "LINKER:-z,defs")
        set_target_properties(ggml-vulkan PROPERTIES OUTPUT_NAME nova-vulkan)
    endblock()
endif()
add_subdirectory("${NOVA_DEPS}/librime" librime EXCLUDE_FROM_ALL)

add_library(nova-layout STATIC
    "${NOVA_UI}/src/model.cc"
    "${NOVA_UI}/src/layout.cc"
    "${NOVA_UI}/src/theme.cc"
    "${NOVA_UI}/src/skin_plan.cc")
target_include_directories(nova-layout PUBLIC "${NOVA_UI}/include")
target_compile_options(nova-layout PRIVATE -ffp-contract=off)

option(NOVA_PREVIEW "Build the native Nova candidate window preview" OFF)
if(NOVA_PREVIEW)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(PANGOCAIRO REQUIRED IMPORTED_TARGET pangocairo)
    add_executable(nova-preview sources/preview.cpp
        "${NOVA_UI}/linux/classic-panel.cpp" "${NOVA_UI}/linux/skin.cpp")
    target_include_directories(nova-preview PRIVATE "${NOVA_UI}/linux")
    target_link_libraries(nova-preview PRIVATE nova-layout Fcitx5::Utils PkgConfig::PANGOCAIRO yaml-cpp::yaml-cpp)
    install(TARGETS nova-preview RUNTIME DESTINATION bin)
endif()

add_library(nova-rime STATIC sources/rime-runtime.cpp)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/upstream.json" NOVA_UPSTREAM)
string(JSON NOVA_RELEASE GET "${NOVA_UPSTREAM}" macos tag)
string(REGEX REPLACE "^v" "" NOVA_RELEASE "${NOVA_RELEASE}")
target_compile_definitions(nova-rime PRIVATE NOVA_VERSION="${NOVA_RELEASE}")
target_link_libraries(nova-rime PRIVATE rime-static)
target_include_directories(nova-rime PUBLIC sources "${NOVA_DEPS}/librime/src")

add_library(nova MODULE sources/engine.cpp sources/font-support.cpp sources/phrases.cpp sources/voice.cpp "${NOVA_UI}/src/rime_glue.cc")
target_link_libraries(nova PRIVATE Fcitx5::Core Fcitx5::Config nova-rime nova-layout
    Fcitx5::Module::Notifications Fontconfig::Fontconfig yaml-cpp::yaml-cpp)
target_link_options(nova PRIVATE "LINKER:--exclude-libs,ALL" "LINKER:-z,defs" "LINKER:-z,nodelete")
target_compile_options(nova PRIVATE -Wall -Wextra -Wpedantic -Wno-missing-field-initializers)
set_target_properties(nova PROPERTIES INSTALL_RPATH "$ORIGIN/private")

add_executable(nova-deploy sources/deploy.cpp)
target_link_libraries(nova-deploy PRIVATE nova-rime)
set_target_properties(nova-deploy PROPERTIES INSTALL_RPATH "$ORIGIN/../lib/private")

# Keep libonnxruntime and microphone handling outside fcitx5.
set(NOVA_ORT "${NOVA_DEPS}/onnxruntime-linux-x64-1.23.2")
add_library(nova-onnxruntime SHARED IMPORTED)
set_target_properties(nova-onnxruntime PROPERTIES
    IMPORTED_LOCATION "${NOVA_ORT}/lib/libonnxruntime.so.1.23.2"
    INTERFACE_INCLUDE_DIRECTORIES "${NOVA_ORT}/include")
add_executable(nova-voice-engine nova-voice/engine/main.cc)
target_compile_definitions(nova-voice-engine PRIVATE NOVA_EMBEDDED_GGML)
target_include_directories(nova-voice-engine PRIVATE "${NOVA_LM_SOURCE_DIR}")
target_link_libraries(nova-voice-engine PRIVATE nova-onnxruntime ggml::ggml ${CMAKE_DL_LIBS})
set_target_properties(nova-voice-engine PROPERTIES INSTALL_RPATH "$ORIGIN/../lib/private")
install(TARGETS nova-voice-engine RUNTIME DESTINATION bin)
install(PROGRAMS nova-voice/nova-voice DESTINATION bin)
install(FILES "${NOVA_ORT}/lib/libonnxruntime.so.1.23.2" DESTINATION lib/private RENAME libonnxruntime.so.1)
install(FILES "${NOVA_ORT}/LICENSE" "${NOVA_ORT}/ThirdPartyNotices.txt" DESTINATION licenses/onnxruntime)

if(BUILD_TESTING)
    add_executable(nova-smoke tests/fcitx-smoke.cpp)
    target_include_directories(nova-smoke PRIVATE sources)
    target_link_libraries(nova-smoke PRIVATE Fcitx5::Core nova-layout)

    add_executable(nova-vulkan-smoke tests/vulkan-smoke.cpp)
    target_compile_definitions(nova-vulkan-smoke PRIVATE NOVA_EMBEDDED_GGML)
    target_include_directories(nova-vulkan-smoke PRIVATE "${NOVA_LM_SOURCE_DIR}")
    target_link_libraries(nova-vulkan-smoke PRIVATE ggml::ggml ${CMAKE_DL_LIBS})

    add_executable(nova-model-lifecycle tests/nova-model-lifecycle.cpp)
    target_link_libraries(nova-model-lifecycle PRIVATE nova-rime)
endif()

install(TARGETS nova LIBRARY DESTINATION lib)
install(TARGETS nova-deploy RUNTIME DESTINATION bin)
