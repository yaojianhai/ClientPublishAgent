#include <CoreServices/CoreServices.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// 随包布局由单个 4 KiB 叶节点保存所有窗口和图标记录。
enum { layoutSize = 16388, leaf = 8196, leafEnd = leaf + 4096 };

static int fail(const char *message)
{
    fprintf(stderr, "%s\n", message);
    return EXIT_FAILURE;
}

int main(int argc, char **argv)
{
    if (argc != 4)
        return fail("用法：set-finder-background <布局模板> <镜像内背景图> <镜像内 .DS_Store>");

    uint8_t layout[layoutSize];
    FILE *input = fopen(argv[1], "rb");
    if (!input)
        return fail("无法打开 Finder 布局模板。");
    size_t count = fread(layout, 1, sizeof layout, input);
    int extra = fgetc(input);
    fclose(input);
    if (count != sizeof layout || extra != EOF || memcmp(layout + 4, "Bud1", 4) != 0 ||
        memcmp(layout + leaf, "\0\0\0\0\0\0\0\6", 8) != 0)
        return fail("Finder 布局模板的叶节点与预期不符。");

    // 在原节点内扩展 icvp 属性表，保留其余窗口和图标记录。
    static const char marker[] = "\0\0\0\1\0.icvpblob";
    size_t lengthOffset = 0;
    for (size_t i = leaf + 8; i + sizeof marker + 11 < leafEnd; i++) {
        if (memcmp(layout + i, marker, sizeof marker - 1) == 0 &&
            memcmp(layout + i + sizeof marker + 3, "bplist00", 8) == 0) {
            lengthOffset = i + sizeof marker - 1;
            break;
        }
    }
    if (!lengthOffset)
        return fail("Finder 布局缺少背景设置。");

    uint32_t oldSize = 0;
    for (size_t i = 0; i < 4; i++)
        oldSize = (oldSize << 8) | layout[lengthOffset + i];
    size_t start = lengthOffset + 4;
    if (oldSize > leafEnd - start)
        return fail("Finder 布局背景设置长度无效。");
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, layout + start, oldSize);
    CFPropertyListRef settings = CFPropertyListCreateWithData(kCFAllocatorDefault, data,
        kCFPropertyListMutableContainers, NULL, NULL);
    CFRelease(data);
    if (!settings || CFGetTypeID(settings) != CFDictionaryGetTypeID())
        return fail("无法读取 Finder 布局背景设置。");

    // 由 macOS 为已挂载镜像内的文件生成别名，记录卷和文件标识。
    AliasHandle alias = NULL;
    Boolean isDirectory = 0;
    if (FSNewAliasFromPath(NULL, argv[2], 0, &alias, &isDirectory) != noErr || !alias)
        return fail("无法生成 DMG 背景文件别名。");
    CFDataRef aliasData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)*alias, GetAliasSize(alias));
    DisposeHandle((Handle)alias);
    int pictureBackground = 2;
    CFNumberRef backgroundType = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pictureBackground);
    CFDictionarySetValue((CFMutableDictionaryRef)settings, CFSTR("backgroundType"), backgroundType);
    CFDictionarySetValue((CFMutableDictionaryRef)settings, CFSTR("backgroundImageAlias"), aliasData);
    CFRelease(backgroundType);
    CFRelease(aliasData);
    CFDataRef updated = CFPropertyListCreateData(kCFAllocatorDefault, settings,
        kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    CFRelease(settings);
    if (!updated)
        return fail("无法保存 Finder 布局背景设置。");

    size_t size = (size_t)CFDataGetLength(updated);
    size_t tail = leafEnd;
    while (tail > start + oldSize && layout[tail - 1] == 0)
        tail--;
    // 最后一个图标记录以两个零字节结尾。
    tail += 2;
    size_t tailSize = tail - (start + oldSize);
    if (tail > leafEnd || size > leafEnd - start - tailSize)
        return fail("Finder 背景设置超出预留空间。");
    memmove(layout + start + size, layout + start + oldSize, tailSize);
    memcpy(layout + start, CFDataGetBytePtr(updated), size);
    CFRelease(updated);
    memset(layout + start + size + tailSize, 0, leafEnd - start - size - tailSize);
    for (size_t i = 0; i < 4; i++)
        layout[lengthOffset + i] = (uint8_t)(size >> (24 - 8 * i));

    FILE *output = fopen(argv[3], "wb");
    if (!output)
        return fail("无法写入 DMG 的 Finder 布局。");
    count = fwrite(layout, 1, sizeof layout, output);
    if (fclose(output) != 0 || count != sizeof layout)
        return fail("写入 DMG 的 Finder 布局失败。");
    return EXIT_SUCCESS;
}
