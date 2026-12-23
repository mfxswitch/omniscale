// SPDX-License-Identifier: MIT
#include "../../src/provider/InputCapture.mm"
#include <cassert>
#include <vector>

int main() {
    @autoreleasepool {
        auto device = MTLCreateSystemDefaultDevice();
        assert(device && "Metal GPU required");
        auto queue = [device newCommandQueue];
        auto d = [MTLFXTemporalScalerDescriptor new];
        d.inputWidth = 320; d.inputHeight = 180;
        d.outputWidth = 640; d.outputHeight = 360;
        d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
        d.motionTextureFormat = MTLPixelFormatRG16Float;
        d.depthTextureFormat = MTLPixelFormatR32Float;
        d.reactiveMaskTextureEnabled = YES;
        d.reactiveMaskTextureFormat = MTLPixelFormatR8Unorm;
        auto s = [d newTemporalScalerWithDevice:device];
        assert(s);
        auto texture = [&](MTLPixelFormat format, int w, int h, int value) {
            auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            td.storageMode = MTLStorageModeShared;
            auto t = [device newTextureWithDescriptor:td];
            unsigned row = w * pixelBytes(format);
            std::vector<unsigned char> data(row*h, value);
            [t replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:data.data() bytesPerRow:row];
            return t;
        };
        s.colorTexture = texture(d.colorTextureFormat,320,180,1);
        s.depthTexture = texture(d.depthTextureFormat,320,180,2);
        s.motionTexture = texture(d.motionTextureFormat,320,180,3);
        s.exposureTexture = texture(MTLPixelFormatR32Float,1,1,4);
        s.reactiveMaskTexture = texture(d.reactiveMaskTextureFormat,320,180,5);
        s.outputTexture = texture(d.outputTextureFormat,640,360,6);
        s.jitterOffsetX = 0.25;
        s.motionVectorScaleY = -180;
        s.depthReversed = YES;
        s.preExposure = 1;
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert(!mkdir(dir.fileSystemRepresentation,0700));
        NSString *path = [dir stringByAppendingPathComponent:@"test.live"];
        omni_capture_start(path.fileSystemRepresentation);
        auto start = [&]() {
            int fd = open([path stringByAppendingString:@".capture"].fileSystemRepresentation,
                          O_CREAT|O_RDWR|O_EXCL,0600);
            assert(fd >= 0);
            for (int i=0; !armed && i<200; i++) usleep(10000);
            assert(armed);
            return fd;
        };
        auto draw = [&](bool modern = false) {
            @autoreleasepool {
                auto cb = [queue commandBuffer];
                MFXSwitchTemporalFrame f = {sizeof(f),(__bridge void *)d,(__bridge void *)s,
                                            (__bridge void *)cb,modern,true};
                omni_capture_frame(&f);
                [cb commit];
                [cb waitUntilCompleted];
                assert(!cb.error);
            }
        };
        auto completed = [&](int fd, int count, Status status) {
            Header h;
            for (int i=0; i<300; i++) {
                if (pread(fd,&h,sizeof(h),0)==sizeof(h) && h.status) break;
                usleep(10000);
            }
            assert(h.status == status && h.count == count);
            assert(h.bytes == lseek(fd,0,SEEK_END) && h.bytes <= 2000000000);
        };
        draw();
        int fd = start();
        draw();
        uint64_t stop = 1;
        assert(pwrite(fd,&stop,8,24)==8);
        completed(fd,1,Finished);
        auto sample = [NSMutableData dataWithLength:lseek(fd,0,SEEK_END)];
        assert(pread(fd,sample.mutableBytes,sample.length,0)==sample.length);
        assert([sample writeToFile:@"build/tests/sample.omnicapture" atomically:YES]);
        uint32_t length;
        assert(pread(fd,&length,4,32)==4);
        auto json = [NSMutableData dataWithLength:length];
        assert(pread(fd,json.mutableBytes,length,36)==length);
        NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        assert([meta[@"descriptor"][@"outputWidth"] intValue]==640);
        assert([meta[@"scaler"][@"isDepthReversed"] boolValue]);
        assert([meta[@"scaler"][@"jitterOffsetX"] floatValue]==0.25);
        assert([meta[@"scaler"][@"motionVectorScaleY"] floatValue]==-180);
        assert([meta[@"reset"] boolValue] && [meta[@"textures"] count]==5);
        int value = 0;
        for (NSString *key in @[@"color",@"depth",@"motion",@"exposure",@"reactiveMask"]) {
            NSDictionary *plane = meta[@"textures"][key];
            assert(plane);
            size_t size = [plane[@"bytesPerRow"] unsignedLongValue]*[plane[@"height"] unsignedLongValue];
            std::vector<unsigned char> data(size);
            assert(pread(fd,data.data(),size,36+length+[plane[@"offset"] unsignedLongValue])==size);
            ++value;
            for (auto byte : data) assert(byte == value);
        }
        close(fd);
        fd = start();
        draw();
        { std::lock_guard lock(gate); current->reserved = maxBytes - 1; }
        draw();
        completed(fd,1,Finished);
        close(fd);
        fd = start();
        draw(true);
        completed(fd,0,Unsupported);
        close(fd);
        fd = start();
        for (int i=0; i<151; ++i) draw();
        completed(fd,150,Finished);
        close(fd);
        rmdir(dir.fileSystemRepresentation);
        puts("Input capture passed");
    }
}
