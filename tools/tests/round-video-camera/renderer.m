#import <AppKit/AppKit.h>
#import <CoreMedia/CoreMedia.h>
#import "TGVideoCameraGLRenderer.h"
#include <stdlib.h>
int main(void) { @autoreleasepool {
CVPixelBufferRef input = NULL;
NSDictionary *options = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
if (CVPixelBufferCreate(kCFAllocatorDefault, 128, 64, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)options, &input)) return 1;
CVPixelBufferLockBaseAddress(input, 0);
uint8_t *base = CVPixelBufferGetBaseAddress(input); size_t row = CVPixelBufferGetBytesPerRow(input);
for (int y=0;y<64;y++) for (int x=0;x<128;x++) { uint8_t *p=base+y*row+x*4; p[0]=x*2; p[1]=y*4; p[2]=128; p[3]=255; }
CVPixelBufferUnlockBaseAddress(input, 0);
CMVideoFormatDescriptionRef fmt = NULL; CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,input,&fmt);
TGVideoCameraGLRenderer *r=[TGVideoCameraGLRenderer new]; r.orientation=AVCaptureVideoOrientationPortrait;
if (![r prepareForInputWithFormatDescription:fmt outputRetainedBufferCountHint:4]) return 2;
if (CMVideoFormatDescriptionGetDimensions(r.outputFormatDescription).width != 64) return 5;
CVPixelBufferRef larger = NULL;
if (CVPixelBufferCreate(kCFAllocatorDefault, 128, 96, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)options, &larger)) return 6;
CMVideoFormatDescriptionRef largerFormat = NULL;
CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, larger, &largerFormat);
[r reset];
if (![r prepareForInputWithFormatDescription:largerFormat outputRetainedBufferCountHint:4]) return 7;
CMVideoDimensions selectedDimensions = CMVideoFormatDescriptionGetDimensions(r.outputFormatDescription);
if (selectedDimensions.width != 96 || selectedDimensions.height != 96) return 8;
r.outputSide = selectedDimensions.width;
[r reset];
if (![r prepareForInputWithFormatDescription:fmt outputRetainedBufferCountHint:4]) return 9;
CMVideoDimensions recordingDimensions = CMVideoFormatDescriptionGetDimensions(r.outputFormatDescription);
if (recordingDimensions.width != 96 || recordingDimensions.height != 96) return 10;
r.outputSide = 64;
[r reset];
if (![r prepareForInputWithFormatDescription:fmt outputRetainedBufferCountHint:4]) return 11;
CFRelease(largerFormat); CFRelease(larger);
for (int zoom=1;zoom<=2;zoom++) {
 r.zoom=zoom; r.mirror=NO; CVPixelBufferRef straight=[r copyRenderedPixelBuffer:input];
 r.mirror=YES; CVPixelBufferRef mirror=[r copyRenderedPixelBuffer:input];
 if (!straight || !mirror) return 3;
 CVPixelBufferLockBaseAddress(straight,kCVPixelBufferLock_ReadOnly); CVPixelBufferLockBaseAddress(mirror,kCVPixelBufferLock_ReadOnly);
 uint8_t *a=CVPixelBufferGetBaseAddress(straight), *b=CVPixelBufferGetBaseAddress(mirror); size_t sa=CVPixelBufferGetBytesPerRow(straight), sb=CVPixelBufferGetBytesPerRow(mirror);
 for (int y=16;y<48;y+=5) for (int x=16;x<48;x+=5) for (int c=0;c<3;c++) {
  int delta=abs((int)a[y*sa+x*4+c]-(int)b[y*sb+(63-x)*4+c]);
  if (delta>3) { fprintf(stderr,"mirror mismatch zoom=%d x=%d y=%d channel=%d delta=%d\n",zoom,x,y,c,delta); return 4; }
 }
 CVPixelBufferUnlockBaseAddress(straight,kCVPixelBufferLock_ReadOnly); CVPixelBufferUnlockBaseAddress(mirror,kCVPixelBufferLock_ReadOnly); CFRelease(straight); CFRelease(mirror);
}
CFRelease(fmt); CFRelease(input); puts("mirror orientation and zoom passed"); return 0; }}
