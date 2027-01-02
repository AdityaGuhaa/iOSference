cmake_minimum_required(VERSION 3.28)
project(engine C CXX)

set(CMAKE_CXX_STANDARD 17)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)

# Metal is built in, but only used where engine_gpu_available says so. The A12 stays on the CPU.
# armv8.2-a+fp16 is a safe subset of the A12 (no dotprod, no i8mm).
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_CPU_ARM_ARCH "armv8.2-a+fp16" CACHE STRING "" FORCE)
set(GGML_METAL ON CACHE BOOL "" FORCE)
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE) # keeps the GPU code inside the library
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_ACCELERATE ON CACHE BOOL "" FORCE)
set(GGML_BLAS ON CACHE BOOL "" FORCE)
set(GGML_BLAS_VENDOR Apple CACHE STRING "" FORCE)

# llama.cpp's folders expect these from its top-level project. They only set warnings and
# collect licence texts for its own programs.
function(llama_add_compile_flags)
endfunction()
function(license_add_file)
endfunction()

set(LLAMA_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../vendor/llama.cpp)
add_subdirectory(${LLAMA_DIR}/ggml ggml)
add_subdirectory(${LLAMA_DIR}/src llama)

# Image input. Video needs an external program, which iOS does not have.
set(LLAMA_SUBPROCESS OFF)
set(MTMD_VIDEO OFF CACHE BOOL "" FORCE)
add_subdirectory(${LLAMA_DIR}/vendor vendor)
add_subdirectory(${LLAMA_DIR}/tools/mtmd mtmd)

add_library(engine STATIC engine.cpp shrink.cpp gpu.m)
target_include_directories(engine PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(engine PUBLIC llama mtmd "-framework Metal" "-framework Foundation")
target_compile_options(engine PRIVATE -Wall -Wextra -Wno-deprecated-declarations)

if (NOT IOS)
    add_executable(engine-cli cli.cpp)
    target_link_libraries(engine-cli PRIVATE engine)
    add_executable(engine-test test.cpp)
    target_link_libraries(engine-test PRIVATE engine)
endif()
