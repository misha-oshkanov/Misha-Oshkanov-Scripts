cmake_minimum_required(VERSION 3.15)
project(reaper_track_selection_follows_item_selection LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(EXT_SOURCES
    src/main.cpp
)

if(APPLE)
    enable_language(OBJCXX)
    list(APPEND EXT_SOURCES src/platform_mac.mm)
elseif(UNIX)
    list(APPEND EXT_SOURCES src/platform_linux.cpp)
endif()

add_library(reaper_track_selection_follows_item_selection SHARED ${EXT_SOURCES})

target_include_directories(reaper_track_selection_follows_item_selection PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

set_target_properties(reaper_track_selection_follows_item_selection PROPERTIES
    PREFIX ""
    OUTPUT_NAME "reaper_track_selection_follows_item_selection"
)

if(WIN32)
    if(MSVC)
        target_compile_options(reaper_track_selection_follows_item_selection PRIVATE /MT /W3)
        target_link_options(reaper_track_selection_follows_item_selection PRIVATE /NODEFAULTLIB:MSVCRT)
    endif()
    target_link_libraries(reaper_track_selection_follows_item_selection PRIVATE user32 gdi32)
    if(MINGW)
        target_link_options(reaper_track_selection_follows_item_selection PRIVATE -static-libgcc -static-libstdc++)
    endif()
elseif(APPLE)
    find_library(COCOA_FRAMEWORK Cocoa)
    find_library(COREGRAPHICS_FRAMEWORK CoreGraphics)
    target_link_libraries(reaper_track_selection_follows_item_selection PRIVATE
        ${COCOA_FRAMEWORK}
        ${COREGRAPHICS_FRAMEWORK}
    )
    # REAPER resolves any external symbol when loading the plug-in.
    target_link_options(reaper_track_selection_follows_item_selection PRIVATE
        -Wl,-undefined,dynamic_lookup
    )
elseif(UNIX)
    find_package(X11 REQUIRED)
    target_link_libraries(reaper_track_selection_follows_item_selection PRIVATE X11::X11)
endif()
