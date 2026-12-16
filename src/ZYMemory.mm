//
//  ZYMemory.mm
//  知遥·王者透视
//

#import "ZYMemory.h"
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#include <vector>
#include <stdlib.h>

namespace {

struct PatByte {
    uint8_t v;
    bool wild;
};

bool ParsePattern(const char *str, std::vector<PatByte> &out) {
    out.clear();
    if (!str || !str[0]) return false;
    const char *p = str;
    auto hexVal = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    while (*p) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;
        if (*p == '?') {
            out.push_back({0, true});
            p++;
            if (*p == '?') p++;
            continue;
        }
        int hi = hexVal(p[0]);
        int lo = p[1] ? hexVal(p[1]) : -1;
        if (hi < 0 || lo < 0) return false;
        out.push_back({(uint8_t)((hi << 4) | lo), false});
        p += 2;
    }
    return out.size() >= 2;
}

struct ImageInfo {
    uintptr_t base;
    size_t size;
};

// 遍历 segment，计算整个镜像从基址起被映射的跨度
bool GetImageInfo(const mach_header_64 *hdr, ImageInfo &info) {
    if (!hdr) return false;
    if (hdr->magic != MH_MAGIC_64) return false;

    const uint8_t *p = (const uint8_t *)(hdr + 1);
    const uint8_t *endCmds = p + hdr->sizeofcmds;

    uintptr_t textVm = 0;
    bool hasText = false;
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (p + 8 > endCmds) break;
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < 8 || p + lc->cmdsize > endCmds) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                textVm = (uintptr_t)seg->vmaddr;
                hasText = true;
            }
        }
        p += lc->cmdsize;
    }
    if (!hasText) return false;

    uintptr_t slide = (uintptr_t)hdr - textVm;
    uintptr_t maxEnd = (uintptr_t)hdr;
    p = (const uint8_t *)(hdr + 1);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (p + 8 > endCmds) break;
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < 8 || p + lc->cmdsize > endCmds) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (seg->vmsize > 0) {
                uintptr_t start = slide + (uintptr_t)seg->vmaddr;
                uintptr_t end = start + (uintptr_t)seg->vmsize;
                if (end > maxEnd) maxEnd = end;
            }
        }
        p += lc->cmdsize;
    }
    info.base = (uintptr_t)hdr;
    info.size = maxEnd - (uintptr_t)hdr;
    return info.size > 0x1000;
}

} // namespace

namespace ZYMem {

bool readBytes(uintptr_t addr, void *dst, size_t size) {
    if (!addr || !dst || !size || addr < 0x1000) return false;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
                                         (vm_address_t)addr,
                                         (vm_size_t)size,
                                         (vm_address_t)dst,
                                         &outSize);
    return kr == KERN_SUCCESS && outSize == (vm_size_t)size;
}

uintptr_t imageBase(const char *name) {
    if (!name || !name[0]) return 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        if (strstr(path, name)) {
            return (uintptr_t)_dyld_get_image_header(i);
        }
    }
    return 0;
}

size_t imageSize(const char *name) {
    uintptr_t base = imageBase(name);
    if (!base) return 0;
    ImageInfo info;
    if (!GetImageInfo((const mach_header_64 *)base, info)) return 0;
    return info.size;
}

uintptr_t findPattern(const char *idaPattern, uintptr_t start, size_t size) {
    std::vector<PatByte> pat;
    if (!ParsePattern(idaPattern, pat)) return 0;
    const size_t plen = pat.size();
    if (!start || size < plen) return 0;

    const size_t chunk = 1024 * 1024;
    std::vector<uint8_t> buf(chunk + plen);
    size_t off = 0;

    while (off + plen <= size) {
        size_t want = (size - off < chunk) ? (size - off) : chunk;
        size_t got = 0;
        if (readBytes(start + off, buf.data(), want)) {
            got = want;
        } else {
            size_t small = (size - off < 0x4000) ? (size - off) : 0x4000;
            if (small >= plen && readBytes(start + off, buf.data(), small)) got = small;
        }
        if (got == 0) {
            off += 0x4000;
            continue;
        }
        for (size_t i = 0; i + plen <= got; i++) {
            size_t j = 0;
            for (; j < plen; j++) {
                if (!pat[j].wild && buf[i + j] != pat[j].v) break;
            }
            if (j == plen) return start + off + i;
        }
        if (off + got >= size) break;
        if (got <= plen) break;
        off += got - (plen - 1);
    }
    return 0;
}

uintptr_t resolvePattern(const char *imageName, const char *idaPattern) {
    if (!idaPattern || !idaPattern[0]) return 0;

    if (imageName && imageName[0]) {
        uintptr_t base = imageBase(imageName);
        size_t sz = imageSize(imageName);
        if (base && sz) {
            uintptr_t r = findPattern(idaPattern, base, sz);
            if (r) return r;
        }
    }

    // 兜底：遍历所有镜像
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const mach_header_64 *hdr = (const mach_header_64 *)_dyld_get_image_header(i);
        ImageInfo info;
        if (!GetImageInfo(hdr, info)) continue;
        uintptr_t r = findPattern(idaPattern, info.base, info.size);
        if (r) return r;
    }
    return 0;
}

} // namespace ZYMem
