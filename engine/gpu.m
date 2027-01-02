#import <Metal/Metal.h>
#include "engine.h"

// llama.cpp's fast matrix code needs GPU family 7: A14 and newer, and every Apple silicon Mac.
bool engine_gpu_available(void) {
    static bool available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        available = [device supportsFamily:MTLGPUFamilyApple7];
        [device release];
    });
    return available;
}
