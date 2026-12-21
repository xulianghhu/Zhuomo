#include "onnxruntime_c_api.h"
#include <CommonCrypto/CommonDigest.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

// This one-page process owns the ORT session. Cancelling it never affects the UI process.
static int infer(const char *model, std::vector<float>& input, int w, int h,
                 std::vector<float>& colors) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) return 14;
    OrtEnv *env = nullptr;
    OrtSessionOptions *options = nullptr;
    OrtSession *session = nullptr;
    OrtMemoryInfo *memory = nullptr;
    OrtValue *tensor = nullptr, *result = nullptr;
    OrtTensorTypeAndShapeInfo *shape = nullptr;
    const int64_t dims[] = {1,5,h,w};
    const char *inputs[] = {"input"}, *outputs[] = {"rgb"};
    const OrtValue *values[] = {nullptr};
    void *data = nullptr;
    size_t count = 0;
    int code = 14;
    auto ok = [&](OrtStatus *s) {
        if (!s) return true;
        api->ReleaseStatus(s);
        return false;
    };
    if (ok(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR,"Zhuomo",&env)) &&
        ok(api->CreateSessionOptions(&options)) &&
        ok(api->SetIntraOpNumThreads(options,4)) &&
        ok(api->CreateSession(env,model,options,&session)) &&
        ok(api->CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&memory)) &&
        ok(api->CreateTensorWithDataAsOrtValue(memory,input.data(),input.size()*sizeof(float),
                                              dims,4,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&tensor))) {
        values[0] = tensor;
        if (ok(api->Run(session,nullptr,inputs,values,1,outputs,1,&result)) &&
            ok(api->GetTensorTypeAndShape(result,&shape)) &&
            ok(api->GetTensorShapeElementCount(shape,&count)) && count == size_t(w*h*3) &&
            ok(api->GetTensorMutableData(result,&data))) {
            const auto *rgb = static_cast<float*>(data);
            colors.assign(rgb,rgb+count);
            code = 0;
        }
    }
    api->ReleaseTensorTypeAndShapeInfo(shape);
    api->ReleaseValue(result);
    api->ReleaseValue(tensor);
    api->ReleaseMemoryInfo(memory);
    api->ReleaseSession(session);
    api->ReleaseSessionOptions(options);
    api->ReleaseEnv(env);
    return code;
}

static bool validModel(const char *path) {
    std::ifstream file(path,std::ios::binary | std::ios::ate);
    if (file.tellg() != 61650260) return false;
    file.seekg(0);
    std::vector<char> bytes(61650260);
    if (!file.read(bytes.data(),bytes.size())) return false;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.data(),static_cast<CC_LONG>(bytes.size()),digest);
    char hex[65];
    for (int i=0;i<32;i++) std::snprintf(hex+2*i,3,"%02x",digest[i]);
    return std::string(hex) == "39660d0047ea6f1a0ddee6aa89054997f95ea566f4d56ff762f66dbcf1a1a7ef";
}

static CGImageRef image(uint8_t *pixels,int w,int h,CGColorSpaceRef space,CGImageRef source = nullptr) {
    auto ctx = CGBitmapContextCreate(pixels,w,h,8,w*4,space,kCGImageAlphaPremultipliedLast);
    if (!ctx) return nullptr;
    if (source) {
        CGContextSetInterpolationQuality(ctx,kCGInterpolationHigh);
        CGContextDrawImage(ctx,CGRectMake(0,0,w,h),source);
    }
    auto result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return result;
}

static CFURLRef url(CFStringRef name) {
    return CFURLCreateWithFileSystemPath(nullptr,name,kCFURLPOSIXPathStyle,false);
}

int main(int argc,char **argv) {
    if (argc != 2 || !validModel(argv[1])) return 12;
    auto src = CGImageSourceCreateWithURL(url(CFSTR("source.png")),nullptr);
    if (!src) return 15;
    auto original = CGImageSourceCreateImageAtIndex(src,0,nullptr);
    if (!original) return 15;
    int width = CGImageGetWidth(original), height = CGImageGetHeight(original);
    if (width<1 || height<1 || width>10000 || height>10000 || width*height>24000000) return 15;
    double scale = std::min(1.,832./std::max(width,height));
    int w = std::max(128,int(std::nearbyint(width*scale/32))*32);
    int h = std::max(128,int(std::nearbyint(height*scale/32))*32);
    auto space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    std::vector<uint8_t> pixels(4*width*height), small(4*w*h);
    auto full = image(pixels.data(),width,height,space,original);
    if (!full) return 15;
    CGImageRelease(full);
    std::vector<uint8_t> gray(width*height);
    for (int i=0;i<width*height;i++) {
        auto p = pixels.data()+4*i;
        gray[i] = (19595*p[0]+38470*p[1]+7471*p[2]+32768)/65536;
        p[0]=p[1]=p[2]=gray[i]; p[3]=255;
    }
    auto scan = image(pixels.data(),width,height,space);
    if (!scan) return 15;
    auto scaled = image(small.data(),w,h,space,scan);
    if (!scaled) return 15;
    CGImageRelease(scan);
    CGImageRelease(scaled);
    std::vector<float> input(w*h*5,0), colors;
    for (int i=0;i<w*h;i++) input[i]=small[4*i]/255.f;
    if (int code = infer(argv[1],input,w,h,colors)) return code;
    for (int i=0;i<w*h;i++) {
        for (int c=0;c<3;c++) {
            float v = colors[c*w*h+i];
            if (!std::isfinite(v)) return 13;
            small[4*i+c]=std::clamp(v*255.f,0.f,255.f);
        }
        small[4*i+3]=255;
    }
    auto prediction = image(small.data(),w,h,space);
    if (!prediction) return 15;
    auto expanded = image(pixels.data(),width,height,space,prediction);
    if (!expanded) return 15;
    CGImageRelease(expanded);
    CGImageRelease(prediction);
    // Keep the scan's luminance envelope, fading neural chroma to zero over dark ink.
    for (int i=0;i<width*height;i++) {
        auto p = pixels.data()+4*i;
        int peak = std::max({p[0],p[1],p[2]});
        float strength = std::clamp((gray[i]-45)/130.f,0.f,1.f);
        for (int c=0;c<3;c++) p[c]=std::clamp(gray[i]+(p[c]-peak)*strength,0.f,255.f);
    }
    auto result = image(pixels.data(),width,height,space);
    auto dst = CGImageDestinationCreateWithURL(url(CFSTR("result.png")),CFSTR("public.png"),1,nullptr);
    if (!result || !dst) return 16;
    CGImageDestinationAddImage(dst,result,nullptr);
    return CGImageDestinationFinalize(dst) ? 0 : 16;
}
