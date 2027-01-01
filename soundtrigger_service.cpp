/*
 * v140: software-trigger soundtrigger@2.2 service (Ambient Music Mod style).
 *
 * AOSP ships android.hardware.soundtrigger@2.0-impl (FetchISoundTriggerHw.cpp)
 * but no service binary, and Samsung's stock image has none either. Without a
 * registered android.hardware.soundtrigger@2.0::ISoundTriggerHw/default,
 * SystemServer's StartSoundTriggerMiddlewareService blocks forever:
 *
 *   DefaultHalFactory.create() -> ISoundTriggerHw.getService(true)
 *
 * getService(true) retries indefinitely, so the FakeHalFactory fallback that
 * SystemServer passes alongside it is never reached, and boot_completed is
 * never set.
 *
 * This binary does exactly what the upstream example service does: register
 * the passthrough implementation of the default instance.
 */

#define LOG_TAG "soundtrigger@2.0-service"

#include <android/hardware/soundtrigger/2.2/ISoundTriggerHw.h>
#include <android/hidl/manager/1.2/IServiceManager.h>
#include <hidl/HidlSupport.h>
#include <hidl/HidlTransportSupport.h>
#include <hidl/ServiceManagement.h>
#include <hidl/Status.h>
#include <log/log.h>

using android::sp;
using android::hardware::configureRpcThreadpool;
using android::hardware::details::getRawServiceInternal;
using android::hardware::joinRpcThreadpool;
using android::hardware::defaultServiceManager1_2;
using android::hardware::soundtrigger::V2_2::ISoundTriggerHw;

int main() {
    configureRpcThreadpool(1, true);
    const std::string descriptor = ISoundTriggerHw::descriptor;
    sp<android::hidl::base::V1_0::IBase> service =
        getRawServiceInternal(descriptor, "default", true /*retry*/, true /*getStub*/);
    if (service == nullptr) {
        ALOGE("Failed to load SoundTrigger 2.2 passthrough implementation");
        return 1;
    }
    sp<android::hidl::manager::V1_2::IServiceManager> sm = defaultServiceManager1_2();
    if (sm == nullptr) {
        ALOGE("Failed to get HIDL service manager 1.2");
        return 1;
    }
    bool registered = false;
    auto ret = service->interfaceChain(
        [&](const android::hardware::hidl_vec<android::hardware::hidl_string>& chain) {
            registered = sm->addWithChain("default", service, chain).withDefault(false);
        });
    if (!ret.isOk() || !registered) {
        ALOGE("Failed to register SoundTrigger 2.2 service under legacy-compatible chain");
        return 1;
    }
    ALOGI("Registered SoundTrigger 2.2 service under interface chain (2.2/2.1/2.0)");
    joinRpcThreadpool();
    return 0;
}
