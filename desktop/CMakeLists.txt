cmake_minimum_required(VERSION 3.21)
project(PhononDocumentReader LANGUAGES CXX)

# Single-config generators otherwise compile without optimization by default.
if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

find_package(Qt6 6.5 REQUIRED COMPONENTS Widgets Multimedia)
qt_standard_project_setup()

add_library(phonon-reader-ui OBJECT
    main_window.cpp main_window.h
    reader_view.cpp reader_view.h
    playback.cpp playback.h
    worker.cpp worker.h
    theme.cpp theme.h
)
qt_add_resources(phonon-reader-ui "reader_styles" PREFIX "/" FILES reader.qss)
target_compile_features(phonon-reader-ui PUBLIC cxx_std_17)
target_include_directories(phonon-reader-ui PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_compile_definitions(phonon-reader-ui PRIVATE PHONON_BACKEND_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../backend")
target_link_libraries(phonon-reader-ui PUBLIC Qt6::Widgets Qt6::Multimedia)

qt_add_executable(phonon-reader MACOSX_BUNDLE main.cpp)
target_link_libraries(phonon-reader PRIVATE phonon-reader-ui)
set_target_properties(phonon-reader PROPERTIES
    MACOSX_BUNDLE_BUNDLE_NAME "Phonon Document Reader"
    MACOSX_BUNDLE_GUI_IDENTIFIER "local.phonon.document-reader"
)

include(CTest)
if(BUILD_TESTING)
    find_package(Qt6 6.5 QUIET COMPONENTS Test)
    if(TARGET Qt6::Test)
        add_executable(reader-tests tests/reader_tests.cpp)
        target_link_libraries(reader-tests PRIVATE phonon-reader-ui Qt6::Test Qt6::Network)
        add_test(NAME reader-tests COMMAND reader-tests)
    endif()
endif()
