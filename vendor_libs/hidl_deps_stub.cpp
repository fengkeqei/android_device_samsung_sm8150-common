// beyond1q: empty translation unit.
//
// device/samsung/sm8150-common/Android.bp's beyond1q_vendor_hidl_deps module
// exists only to carry shared_libs dependency edges, so that Soong builds the
// vendor variants of the HIDL interface libraries the Samsung vendor blobs link
// against. A cc_library_shared needs at least one source file; nothing here is
// ever called.
extern "C" void beyond1q_vendor_hidl_deps_anchor() {}
