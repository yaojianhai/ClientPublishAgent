#include <CoreServices/CoreServices.h>
#include <limits.h>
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

// 从只读成品重新解析别名。即使有同名卷，也必须命中当前镜像内的文件。
static int verifyBackground(CFDictionaryRef settings, const FSRef *store, const FSRef *expected,
                            const char *background)
{
    CFNumberRef type = CFDictionaryGetValue(settings, CFSTR("backgroundType"));
    CFDataRef data = CFDictionaryGetValue(settings, CFSTR("backgroundImageAlias"));
    int value = 0;
    if (!type || CFGetTypeID(type) != CFNumberGetTypeID() ||
        !CFNumberGetValue(type, kCFNumberIntType, &value) || value != 2 ||
        !data || CFGetTypeID(data) != CFDataGetTypeID() || CFDataGetLength(data) < 8)
        return fail("DMG 的 Finder 布局没有设置图片背景。");

    FSRef resolved;
    Boolean changed = 0;
    Handle copy = NULL;
    if (PtrToHand(CFDataGetBytePtr(data), &copy, CFDataGetLength(data)) != noErr)
        return fail("无法读取 DMG 背景文件别名。");
    OSErr status = FSResolveAliasWithMountFlags(store, (AliasHandle)copy, &resolved,
        &changed, kResolveAliasFileNoUI);
    DisposeHandle(copy);
    if (status != noErr) {
        fprintf(stderr, "Finder 背景别名解析失败 (FSResolveAliasWithMountFlags=%d)，预期：%s\n",
                (int)status, background);
        return EXIT_FAILURE;
    }
    status = FSCompareFSRefs(&resolved, expected);
    if (status != noErr) {
        UInt8 path[PATH_MAX];
        OSStatus pathStatus = FSRefMakePath(&resolved, path, sizeof path);
        fprintf(stderr, "Finder 背景别名目标不符 (FSCompareFSRefs=%d)，预期：%s，实际：%s\n",
                (int)status, background, pathStatus == noErr ? (const char *)path : "路径不可用");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}

int main(int argc, char **argv)
{
    if (argc != 4 || (strcmp(argv[1], "--write") && strcmp(argv[1], "--verify")))
        return fail("用法：set-finder-background <--write 或 --verify> <挂载目录> <镜像内背景图>");

    const int verify = strcmp(argv[1], "--verify") == 0;
    const char *root = argv[2], *background = argv[3];
    char store[PATH_MAX];
    int length = snprintf(store, sizeof store, "%s/.DS_Store", root);
    if (length < 0 || (size_t)length >= sizeof store)
        return fail("DMG 挂载目录过长。");

    uint8_t layout[layoutSize];
    FILE *input = fopen(store, "rb");
    if (!input)
        return fail("无法打开 Finder 布局文件。");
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

    // 创建和解析都以实际存放别名的文件为起点，不用卷根目录代替该文件。
    FSRef storeRef, targetRef;
    Boolean isDirectory = 0;
    if (FSPathMakeRef((const UInt8 *)store, &storeRef, NULL) != noErr ||
        FSPathMakeRef((const UInt8 *)background, &targetRef, &isDirectory) != noErr || isDirectory) {
        CFRelease(settings);
        return fail("找不到当前 DMG 内的 .DS_Store 或安装背景图。");
    }
    if (verify) {
        int result = verifyBackground((CFDictionaryRef)settings, &storeRef, &targetRef, background);
        CFRelease(settings);
        return result;
    }

    AliasHandle alias = NULL;
    OSErr status = FSNewAlias(&storeRef, &targetRef, &alias);
    if (status != noErr || !alias) {
        CFRelease(settings);
        fprintf(stderr, "无法生成 DMG 背景文件别名 (FSNewAlias=%d)：%s\n", (int)status, background);
        return EXIT_FAILURE;
    }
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

    FILE *output = fopen(store, "wb");
    if (!output)
        return fail("无法写入 DMG 的 Finder 布局。");
    count = fwrite(layout, 1, sizeof layout, output);
    if (fclose(output) != 0 || count != sizeof layout)
        return fail("写入 DMG 的 Finder 布局失败。");
    return EXIT_SUCCESS;
}
