// Tests the gfxstream sync layer's ES 3.2 pieces on the Mac, under the
// sanitizers: the GLES version selector (debug.avo.gl.max), the ANGLE
// read-only constructor, the custom border
// colour the layer takes to Metal's six, and the read that settles
// whether the image's ANGLE knows exposeES32ForTesting. The blocks are
// extracted verbatim from src/vk_layer.c by run.sh, so what is tested is
// what ships.
//
// Simulate Android's GLES settings before the driver's constructor runs.
#include <assert.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <vulkan/vulkan.h>

#define PROP_VALUE_MAX 92
#define LOG(...) ((void)0)

int __system_property_get(const char* name, char* value) {
    const char* source = strcmp(name, "debug.avo.gl.max") == 0 ? "HARNESS_GL_MAX" : "HARNESS_ES32";
    const char* read = getenv(source);
    if (!read) read = "";
    snprintf(value, PROP_VALUE_MAX, "%s", read);
    return (int)strlen(read);
}

// An environment write during driver load is unsafe even when it repeats
// an existing value. Reject any such call from the extracted driver code.
#pragma GCC poison setenv putenv unsetenv clearenv
#include "es32_blocks.inc"

static int checks = 0;
#define CHECK(what, condition)                                                        \
    do {                                                                              \
        checks++;                                                                     \
        if (!(condition)) {                                                           \
            fprintf(stderr, "FAIL %s (%s:%d)\n", what, __FILE__, __LINE__);           \
            return 1;                                                                 \
        }                                                                             \
    } while (0)

int main(void) {
    const char* expected = getenv("HARNESS_EXPECT");
    const char* actual = getenv("ANGLE_FEATURE_OVERRIDES_ENABLED");
    CHECK("process overrides preserved", expected ? actual && !strcmp(expected, actual) : !actual);

    // The constructor has already run. Exercise the parser without changing environ.
    const char* expectedMax = getenv("HARNESS_EXPECT_MAX");
    CHECK("version", expectedMax && gles_max() == atoi(expectedMax));

    // The border-colour corners stay exact; anything else is rounded.
    bool rounded = true;
    VkClearColorValue color = {.float32 = {0, 0, 0, 0}};
    CHECK("float transparent black", nearest_border_color(true, &color, &rounded) == VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK && !rounded);
    color.float32[3] = 1.0f;
    CHECK("float opaque black", nearest_border_color(true, &color, &rounded) == VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK && !rounded);
    for (int i = 0; i < 4; i++) color.float32[i] = 1.0f;
    CHECK("float opaque white", nearest_border_color(true, &color, &rounded) == VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE && !rounded);
    color.float32[0] = 0.25f;
    CHECK("float rounded to white", nearest_border_color(true, &color, &rounded) == VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE && rounded);
    VkClearColorValue ints = {.int32 = {0, 0, 0, 0}};
    CHECK("int transparent black", nearest_border_color(false, &ints, &rounded) == VK_BORDER_COLOR_INT_TRANSPARENT_BLACK && !rounded);
    ints.int32[3] = 1;
    CHECK("int opaque black", nearest_border_color(false, &ints, &rounded) == VK_BORDER_COLOR_INT_OPAQUE_BLACK && !rounded);
    ints.int32[0] = ints.int32[1] = ints.int32[2] = 1;
    CHECK("int opaque white", nearest_border_color(false, &ints, &rounded) == VK_BORDER_COLOR_INT_OPAQUE_WHITE && !rounded);
    ints.int32[0] = 7;
    CHECK("int rounded to white", nearest_border_color(false, &ints, &rounded) == VK_BORDER_COLOR_INT_OPAQUE_WHITE && rounded);

    // The library scan: a name across the 64 KiB read boundary is found,
    // a near miss is not, and a library that will not open — or will not
    // read (a directory) — says nothing either way.
    const char* scratch = getenv("HARNESS_SCRATCH");
    char path[256];
    snprintf(path, sizeof path, "%s/hit", scratch);
    FILE* file = fopen(path, "wb");
    assert(file);
    char filler[70000];
    memset(filler, 'x', sizeof filler);
    fwrite(filler, 1, 65530, file);  // the name starts 6 bytes before the boundary
    fwrite("exposeES32ForTesting", 1, 20, file);
    fwrite(filler, 1, 4000, file);
    fclose(file);
    CHECK("a name across the boundary", angle_knows_the_feature(path));
    snprintf(path, sizeof path, "%s/miss", scratch);
    file = fopen(path, "wb");
    fwrite(filler, 1, 70000, file);
    fwrite("exposeES32ForTestin", 1, 19, file);  // one byte short
    fwrite(filler, 1, 4000, file);
    fclose(file);
    CHECK("a near miss", !angle_knows_the_feature(path));
    CHECK("a library that will not open", angle_knows_the_feature("/no/such/library"));
    CHECK("a library that will not read", angle_knows_the_feature(scratch));

    printf("es32: %d checks passed\n", checks);
    return 0;
}
