// Anchor that pulls the 64-bit vendor variant of
// android.hardware.keymaster@4.1 into the build graph.
//
// The stock TEE libkeymaster4support.so DT_NEEDs that interface library by
// soname. Because it is a prebuilt, declaring it in shared_libs creates no
// link edge, so Soong never built/installed the vendor/lib64 copy (only the
// 32-bit vendor/lib variant, which the 64-bit TEE service cannot use). This
// module really links against the interface, which forces Soong to build and
// install vendor/lib64/android.hardware.keymaster@4.1.so.
extern "C" void ksu_keymaster41_anchor() {}