cmake_minimum_required(VERSION 3.20)

project(uclc_core VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED OFF)
set(CMAKE_C_EXTENSIONS OFF)

if(MSVC AND NOT DEFINED CMAKE_MSVC_RUNTIME_LIBRARY)
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

include(CTest)

set(UCLC_THIRD_PARTY_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/../third_party"
    CACHE PATH "Directory containing fetched native third-party dependencies"
)

set(UCLC_BIN_OUTPUT_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/../../bin"
    CACHE PATH "Output directory for the uclc-core executable"
)

set(_uclc_fetch_hint
    "Run: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/fetch-deps.ps1 -Arch win-x64 -LockFile native/deps.lock.json"
)

set(_uclc_yyjson_c "${UCLC_THIRD_PARTY_DIR}/yyjson/yyjson.c")
set(_uclc_yyjson_h "${UCLC_THIRD_PARTY_DIR}/yyjson/yyjson.h")
set(_uclc_sqlite_c "${UCLC_THIRD_PARTY_DIR}/sqlite/sqlite3.c")
set(_uclc_sqlite_h "${UCLC_THIRD_PARTY_DIR}/sqlite/sqlite3.h")
set(_uclc_doctest_h "${UCLC_THIRD_PARTY_DIR}/doctest/doctest.h")

if(NOT EXISTS "${_uclc_yyjson_c}" OR NOT EXISTS "${_uclc_yyjson_h}")
    message(FATAL_ERROR
        "Missing yyjson third-party source under '${UCLC_THIRD_PARTY_DIR}/yyjson'.\n${_uclc_fetch_hint}"
    )
endif()

if(NOT EXISTS "${_uclc_sqlite_c}" OR NOT EXISTS "${_uclc_sqlite_h}")
    message(FATAL_ERROR
        "Missing SQLite amalgamation under '${UCLC_THIRD_PARTY_DIR}/sqlite'.\n${_uclc_fetch_hint}"
    )
endif()

if(BUILD_TESTING AND NOT EXISTS "${_uclc_doctest_h}")
    message(FATAL_ERROR
        "Missing doctest header '${_uclc_doctest_h}' required when BUILD_TESTING=ON.\n${_uclc_fetch_hint}"
    )
endif()

function(uclc_apply_strict_warnings target_name)
    if(MSVC)
        target_compile_options(${target_name} PRIVATE /W4 /utf-8)
        if(MSVC_VERSION GREATER_EQUAL 1929)
            target_compile_options(${target_name} PRIVATE /external:W0)
        endif()
    else()
        target_compile_options(${target_name} PRIVATE
            -Wall
            -Wextra
            -Wpedantic
            -finput-charset=UTF-8
            -fexec-charset=UTF-8
        )
    endif()
endfunction()

function(uclc_apply_static_link target_name)
    if(MINGW)
        target_link_options(${target_name} PRIVATE
            -static
            -static-libgcc
            -static-libstdc++
            $<$<CONFIG:Release>:-s>
        )
    endif()
endfunction()

# Third-party C dependencies (yyjson + SQLite amalgamation with FTS5)
add_library(uclc_third_party STATIC
    "${_uclc_yyjson_c}"
    "${_uclc_sqlite_c}"
)

target_include_directories(uclc_third_party SYSTEM PUBLIC
    "${UCLC_THIRD_PARTY_DIR}/yyjson"
    "${UCLC_THIRD_PARTY_DIR}/sqlite"
)

target_compile_definitions(uclc_third_party PUBLIC
    SQLITE_ENABLE_FTS5
    SQLITE_THREADSAFE=1
    SQLITE_DEFAULT_MEMSTATUS=0
    SQLITE_OMIT_DEPRECATED
    SQLITE_OMIT_LOAD_EXTENSION
    SQLITE_DQS=0
)

if(MSVC)
    target_compile_options(uclc_third_party PRIVATE /w /utf-8)
else()
    target_compile_options(uclc_third_party PRIVATE -w)
endif()

# Core daemon static library
add_library(uclc_core_lib STATIC
    src/config_store.cpp
    src/framing.cpp
    src/json_rpc.cpp
    src/pipe_server.cpp
    src/parent_watchdog.cpp
    src/catia/catia_platform.cpp
    src/catia/command_capture.cpp
    src/catia/command_catalog.cpp
    src/catia/toolbar_state.cpp
    src/edge/edge_advisor_engine.cpp
    src/edge/edge_brep.cpp
    src/edge/edge_cache.cpp
    src/edge/edge_com_scanner.cpp
    src/edge/edge_geometry.cpp
)

target_include_directories(uclc_core_lib PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
)

target_compile_definitions(uclc_core_lib PUBLIC
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    UNICODE
    _UNICODE
    _WIN32_WINNT=0x0601
    WINVER=0x0601
)

target_link_libraries(uclc_core_lib PUBLIC
    uclc_third_party
    kernel32
    advapi32
    user32
    gdi32
    ole32
    oleaut32
    oleacc
    uuid
    psapi
)

uclc_apply_strict_warnings(uclc_core_lib)

# Core daemon executable
add_executable(uclc-core
    src/main.cpp
)

target_link_libraries(uclc-core PRIVATE uclc_core_lib)
uclc_apply_strict_warnings(uclc-core)
uclc_apply_static_link(uclc-core)

set_target_properties(uclc-core PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${UCLC_BIN_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${UCLC_BIN_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${UCLC_BIN_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${UCLC_BIN_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_MINSIZEREL "${UCLC_BIN_OUTPUT_DIR}"
)

# Unit tests (doctest + CTest)
if(BUILD_TESTING)
    add_executable(uclc_core_tests
        tests/test_main.cpp
        tests/test_config_store.cpp
        tests/test_framing.cpp
        tests/test_json_rpc.cpp
        tests/test_pipe_server.cpp
        tests/test_catia_platform.cpp
        tests/test_command_capture.cpp
        tests/test_command_catalog.cpp
        tests/test_toolbar_state.cpp
        tests/test_edge_brep.cpp
        tests/test_edge_com_scanner.cpp
        tests/test_edge_geometry.cpp
        tests/test_edge_advisor_engine.cpp
    )

    target_include_directories(uclc_core_tests SYSTEM PRIVATE
        "${UCLC_THIRD_PARTY_DIR}/doctest"
    )

    target_link_libraries(uclc_core_tests PRIVATE uclc_core_lib)
    uclc_apply_strict_warnings(uclc_core_tests)
    uclc_apply_static_link(uclc_core_tests)

    add_test(NAME uclc_core_unit COMMAND uclc_core_tests)
endif()
