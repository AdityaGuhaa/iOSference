cmake_minimum_required(VERSION 3.28)
project(engine C CXX)

set(CMAKE_CXX_STANDARD 17)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)

# The A12 GPU lacks the SIMD-group features llama.cpp needs, so this is a CPU build.
# armv8.2-a+fp16 is a safe subset of the A12 (no dotprod, no i8mm).
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_CPU_ARM_ARCH "armv8.2-a+fp16" CACHE STRING "" FORCE)
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_ACCELERATE ON CACHE BOOL "" FORCE)
set(GGML_BLAS ON CACHE BOOL "" FORCE)
set(GGML_BLAS_VENDOR Apple CACHE STRING "" FORCE)

# llama.cpp's src/ expects this from its top-level project; it only sets warnings and sanitizers.
function(llama_add_compile_flags)
endfunction()

set(LLAMA_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../vendor/llama.cpp)
add_subdirectory(${LLAMA_DIR}/ggml ggml)
add_subdirectory(${LLAMA_DIR}/src llama)

add_library(engine STATIC engine.cpp)
target_include_directories(engine PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(engine PUBLIC llama)
target_compile_options(engine PRIVATE -Wall -Wextra -Wno-deprecated-declarations)

if (NOT IOS)
    add_executable(engine-cli cli.cpp)
    target_link_libraries(engine-cli PRIVATE engine)
    add_executable(engine-test test.cpp)
    target_link_libraries(engine-test PRIVATE engine)
endif()
