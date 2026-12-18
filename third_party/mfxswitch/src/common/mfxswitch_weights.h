// SPDX-License-Identifier: MIT
// Objective-C++ reader for MFXSwitch weights. No registration or writes.
#pragma once
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <cerrno>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#if TARGET_OS_OSX
#include "mfxswitch_registry.h"
#endif

namespace mfxswitch_weights {

static inline std::string sha256_bytes(const void *bytes, size_t length) {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    auto p = static_cast<const unsigned char *>(bytes);
    while (length) {
        CC_LONG n = length > UINT32_MAX ? UINT32_MAX : CC_LONG(length);
        CC_SHA256_Update(&context, p, n);
        p += n;
        length -= n;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    const char *hex = "0123456789abcdef";
    std::string result;
    result.reserve(64);
    for (unsigned char byte : digest) {
        result += hex[byte >> 4];
        result += hex[byte & 15];
    }
    return result;
}

// First three 11-bit groups, most significant bit first. The full digest
// remains the identity. No additional checksum or hashing step is involved.
static inline std::string legacyWeightName(const std::string &digest) {
    if (digest.size() != 64 || digest.find_first_not_of("0123456789abcdef") != std::string::npos)
        return {};
    static constexpr const char *words[] = {
#include "bip39_english.inc"
    };
    static_assert(sizeof(words) / sizeof(*words) == 2048);
    uint64_t prefix = 0;
    for (size_t i = 0; i < 9; ++i) {
        char c = digest[i];
        prefix = (prefix << 4) | (c <= '9' ? c - '0' : c - 'a' + 10);
    }
    std::string name;
    for (int shift : {25, 14, 3}) {
        name += words[(prefix >> shift) & 2047];
        name += '-';
    }
    return name + digest;
}

// Catalog fingerprints allow direct opens when the manifest supplies only a digest.
static inline std::string catalogFingerprint(const std::string &digest) {
    if (digest == "a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a") return "056009e9906edc52";
    if (digest == "3c42fc6eabfa9b5b1e489df0e9b2f58e3f9fa22048c584f6839bb27d32a0640e") return "c50c122c9bc211ff";
    if (digest == "4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e") return "3ab7b680cac025fd";
    if (digest == "4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7") return "e2079488e6468028";
    if (digest == "9e4963e5140807c4f32876b8d2f93bb58480a861d361e27472c25c245ba11df5") return "e33159e34bc40763";
    if (digest == "3c27fcb1c007ff794f53232e49743831fec8bc16dad6d47263e9870f2194b90d") return "a7a4257ec445edb0";
    if (digest == "780e209fd305dbce487e84281d17334dc07013052969b17a64c1cab95130448f") return "78f195f67679a964";
    if (digest == "94053fedcdfa5188d254ce8ba0c148003bb26a803aed0ff1c6fc3541359181c7") return "64e062483b0cc602";
    if (digest == "3663f7b44b9d1ad37a0f91b0bd0df94a81dfcb1269ad68673a0b1e7e3bff4b54") return "fa40d93ae5d734b4";
    if (digest == "11b36a3359707947921fe00d327e80704fda35033fa8a0a3fe765cf775703963") return "0fd76f75ef813bbb";
    if (digest == "8b435c7c4e9774836d5fcc7ffe3b668888d2d29ca89e484bbc70af5b4473068f") return "2d158e5262adf1e0";
    if (digest == "f29b3d35798ec2f2b6469717dc7725ac02695dded9275d65ad0417647544c327") return "7858915d5076492c";
    if (digest == "5ee041b8291bd85d71ed79c519ba7dc0c965e19370d330b9b041c82e0134b86a") return "107ba5e59a1c7397";
    if (digest == "03b602f5496ad2a7000d82f1fb5c8c1b523e8c0a35106e91ff8ae737e4a45b74") return "55d39d9c65581c30";
    if (digest == "774a3c8bf51eee0621e794eed8cc44d1f719b2c9814276abbeb49767065c7717") return "dec19a8f688b49d8";
    if (digest == "4607b24ba51a6a2aa680a8a862cc65d27e4fb15c7c5c75a719b24eaaf3508460") return "12d607d2763d6b40";
    if (digest == "5fe0e9000e640e6ca85905f3989f1d7602605c53aebb02b94d67c25c87641ba0") return "f0fbb1fa546038d8";
    if (digest == "58c9bc48907f0528248237ae9daad5e2fc4ba67691fd4ed2253bc276f1c84058") return "6e6f3f3bb836f9c6";
    if (digest == "dcf86e9b44bf64458772ce20808ad69249a452d717297c1339d0451c870ef261") return "271b3a9cca10e3d2";
    if (digest == "a07d71ffec1cfcc58d8e3593cc6ffc60afb3c9e982df1de1820111e9468f9f42") return "4b31d296c1ef7dbd";
    if (digest == "8a9fc64dda961e36b0ac056e9ff986892b51cf9423a123b1da41d1ddc22c4e88") return "2237fc71e208d8de";
    if (digest == "8f223b24b103ade60cb7b2729ca3134be408d36ff4d6ab2db3f791cdbb78e004") return "a3cdc39ebf367fa9";
    if (digest == "5bf97dfd0298893cc5c3e8bfc05b8b90634ae2dcf481fdb60ae7a39252f3f95f") return "1b437c817fc0e3d4";
    if (digest == "6ddaa8060f741fc6587bc48ef92a1c0e5b0963ce9b6795187f1359d1d5429b6c") return "89bc6f24eeb7123d";
    if (digest == "75fc54bb78baa5b6366d94697258c88b675174e0c412a292fe8595b71ee08c1d") return "61590e67c90c4002";
    if (digest == "f05d6b36fd1827034e0b0b69adc7c3cdef7d7dbc37cc2de8a022c884924fb027") return "22a51d13a51a3b1a";
    if (digest == "a0d29be9a6edfb021ada0f7b22d440402f3761ed2f2a34232b3e89d882767a0e") return "5eb7610184c8cdf2";
    if (digest == "09d3cbcc0369fec353c3ffd84bc4c76a5aa67d34dfd3d0c9ac9b7d5f40378d8e") return "60c653c04cc9ecc6";
    if (digest == "b864672a3445724e20fc0ecd1d7b197f3633842154c57303c11d5558f9fa9429") return "0b96a14fcd02ad68";
    if (digest == "6a6a187e99f527b0040d49ade86092c0ad703cc0b6979d92cd6207ab7bbe6bff") return "887882532fc1db75";
    if (digest == "37dadfd2e4c41d493eadd73afb9673b8dd61cd237dc797b1f8cb4e1984dcc434") return "fce0125e59313cfa";
    if (digest == "4b4e23232ca8b758904c2432a7f33752b8d46576856472c097ff592ade1efd5b") return "611cf2dd4cf9d018";
    if (digest == "5e26fe17bb50bc9ed7e17f14a0a5fc0bb32884494782e9436c7a5997a2e0a209") return "6854b6d9d48a6cdd";
    if (digest == "f26b7067e65e8f14b8fd4626970aacb0867990c22cc4290c1adfc2b3017a469c") return "0a90568b22b0cef5";
    if (digest == "7dcf753a497521b21c019e0e94c24b04cc98c5d7e0d3f68d0a32ece54008bdfa") return "b072039def8c42bb";
    if (digest == "3963be28128afd4604289b1df237ef897fdc983ec1db852c5578ab1360041765") return "b02568cf5a0414e6";
    if (digest == "b48ae71cfeade0f711fa7f391065fe67ae9c7982d44cef88adf029abe4c0244f") return "4932ec27d1623bb4";
    if (digest == "22c3137a3844cfb719f67e4b2bef6e326e1aee056eac9491b4756b13eba709bf") return "dba16356d88718e7";
    if (digest == "cd2184bc24e866b9fec40cfcde65ccaf73928d9a39ebd1efdbfffa6d528aec5f") return "fe9c7433d1c6f744";
    if (digest == "f90c3ed97e346be6700fb2dde9e8342e285d6f87846bd24921d0c24ab0073491") return "5c09d1e158411663";
    return {};
}

static inline std::string weightName(const std::string &digest, std::string fingerprint = {}) {
    auto name = legacyWeightName(digest);
    if (name.empty()) return {};
    if (fingerprint.empty()) fingerprint = catalogFingerprint(digest);
    if (fingerprint.empty()) return name;
    if (fingerprint.size() != 16 || fingerprint.find_first_not_of("0123456789abcdef") != std::string::npos)
        return {};
    return name.insert(name.size() - 64, fingerprint + "-");
}

// Read from one descriptor and hash the actual bytes the caller will use.
// Bound allocation by the model's expected size even for an untrusted store.
static inline NSData *readAndClose(int fd, size_t size, const std::string &digest) {
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size != off_t(size)) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = read(fd, static_cast<char *>(data.mutableBytes) + offset, size - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        offset += n;
    }
    close(fd);
    return offset == size && sha256_bytes(data.bytes, size) == digest ? data : nil;
}

static inline NSData *resolve(NSString *local, const std::string &modelID, size_t size,
                              const std::string &digest, NSString *testRegistry = nil,
                              const std::string &fingerprint = {}) {
    if (digest.size() != 64 || digest.find_first_not_of("0123456789abcdef") != std::string::npos)
        return nil;
    if (local) {
        int fd = open(local.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
        if (NSData *bytes = readAndClose(fd, size, digest)) return bytes;
    }
#if TARGET_OS_OSX
    if (modelID.empty() || modelID == "." || modelID == ".." ||
        modelID.find_first_of("/\\") != std::string::npos || modelID.find('\0') != std::string::npos)
        return nil;
    NSString *model = [NSString stringWithUTF8String:modelID.c_str()];
    if (!model) return nil;
    NSString *registry = testRegistry ?: mfxswitch::registryDirectory();
    if (!registry.isAbsolutePath) return nil;
    NSString *root = [registry stringByAppendingPathComponent:@"weights/sha256"];
    NSString *folder = [root stringByAppendingPathComponent:model];
    // A sandbox can allow the final target without allowing access to the
    // model directory. Reject a visible directory link, but never require
    // directory access to read a known digest.
    struct stat st;
    if (lstat(folder.fileSystemRepresentation, &st) == 0 && !S_ISDIR(st.st_mode)) return nil;
    const auto current = weightName(digest, fingerprint);
    if (current.empty()) return nil;
    const auto legacy = legacyWeightName(digest);
    const std::string names[] = {current, legacy, digest};
    for (int i = current == legacy ? 1 : 0; i < 3; ++i) {
        const auto &name = names[i];
        NSString *path = [folder stringByAppendingPathComponent:@(name.c_str())];
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY);
        if (fd >= 0) return readAndClose(fd, size, digest);
        if (errno != ENOENT) return nil;
    }
    return nil;
#else
    (void)fingerprint;
    (void)testRegistry;
    (void)modelID;
    return nil;
#endif
}

} // namespace mfxswitch_weights
