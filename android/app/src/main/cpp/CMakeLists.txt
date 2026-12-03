cmake_minimum_required(VERSION 3.22.1)
project(message_node LANGUAGES CXX)

add_library(node SHARED IMPORTED)
set_target_properties(node PROPERTIES IMPORTED_LOCATION
    "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libnode.so")
add_library(message_node SHARED native-node.cpp)
target_include_directories(message_node PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/node/include/node")
target_compile_features(message_node PRIVATE cxx_std_20)
target_link_options(message_node PRIVATE "-Wl,-z,max-page-size=16384")
target_link_libraries(message_node PRIVATE node android log)
