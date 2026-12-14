# SPDX-License-Identifier: GPL-3.0-or-later

# The portable ZIP has no installer. Only the explicit command creates a link.
function(material_shortcut target entry)
    add_executable(${target} ${entry} Shortcut.cpp)
    set_target_properties(${target} PROPERTIES AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
    target_include_directories(${target} PRIVATE "${PROJECT_SOURCE_DIR}/src")
    target_link_libraries(${target} PRIVATE ole32 shell32 propsys shlwapi uuid)
endfunction()

material_shortcut(material-audio-shortcut main.cpp)
# tools/build-windows.ps1 builds only the swiftify target without -Test.
add_dependencies(swiftify material-audio-shortcut)
install(TARGETS material-audio-shortcut RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

if(BUILD_TESTING)
    material_shortcut(tst_material_shortcut TestShortcut.cpp)
    add_test(NAME windows_start_menu_shortcut COMMAND tst_material_shortcut)
endif()
