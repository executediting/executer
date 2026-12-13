cmake_minimum_required(VERSION 3.18)
project(executor_engine VERSION 2.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(executor_engine SHARED
    src/engine_core.cpp
)

target_include_directories(executor_engine PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

if(ANDROID)
    find_library(LOG_LIB log)
    target_link_libraries(executor_engine PRIVATE ${LOG_LIB})
    target_compile_definitions(executor_engine PRIVATE EXECUTOR_ANDROID=1)
elseif(WIN32)
    target_compile_definitions(executor_engine PRIVATE EXECUTOR_DESKTOP=1 EXECUTOR_EXPORTS=1 NOMINMAX WIN32_LEAN_AND_MEAN)
else()
    target_compile_definitions(executor_engine PRIVATE EXECUTOR_DESKTOP=1)
endif()
