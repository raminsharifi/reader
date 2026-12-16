cmake_minimum_required(VERSION 3.22)
project(PhononAudio LANGUAGES CXX)

find_package(oboe REQUIRED CONFIG)
add_library(audiocpp SHARED IMPORTED)
set_target_properties(audiocpp PROPERTIES
    IMPORTED_LOCATION "${CMAKE_CURRENT_SOURCE_DIR}/vendor/${ANDROID_ABI}/libaudiocpp.so"
    INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/vendor")

add_library(phonon_audio SHARED PhononAudioEngine.cpp)
target_compile_features(phonon_audio PRIVATE cxx_std_17)
target_compile_options(phonon_audio PRIVATE -Wall -Wextra -Werror)
target_link_options(phonon_audio PRIVATE -Wl,-z,max-page-size=16384)
target_link_libraries(phonon_audio PRIVATE audiocpp oboe::oboe log)
