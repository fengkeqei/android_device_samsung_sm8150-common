/*
 * sehcamids: ask the Samsung camera provider HAL for the extra camera ids it
 * exposes through its vendor extension.
 *
 * AOSP's camera service only consumes ICameraProvider::getCameraIdList(),
 * which on this device lists 4 physical cameras. Samsung's libcameraservice
 * additionally calls ISehCameraProvider::sehGetCameraIdList() and registers
 * the returned ids (20/21/23, 50/52, ...) so the stock Camera app can reach
 * logical multi-camera sessions. That interface is not in the AOSP tree, so
 * this tool calls it over raw hwbinder: transaction code 10, no arguments,
 * reply = hardware::Status + hidl_vec<hidl_string>.
 *
 * The reply is parsed with the same libhidlbase helpers the generated proxy
 * would use, so it stays ABI-correct.
 */
#include <android/hidl/base/1.0/IBase.h>
#include <android/hidl/manager/1.0/IServiceManager.h>
#include <hidl/HidlBinderSupport.h>
#include <hidl/HidlSupport.h>
#include <hidl/Status.h>
#include <hwbinder/Parcel.h>
#include <stdio.h>

using android::sp;
using android::status_t;
using android::hardware::hidl_string;
using android::hardware::hidl_vec;
using android::hardware::Parcel;
using android::hardware::Status;
using android::hidl::base::V1_0::IBase;

static const char kFqName[] =
        "vendor.samsung.hardware.camera.provider@4.0::ISehCameraProvider";
static const char kInstance[] = "legacy/0";
static constexpr uint32_t kSehGetCameraIdList = 10;

int main() {
    auto sm = android::hidl::manager::V1_0::IServiceManager::getService();
    if (sm == nullptr) {
        printf("sehcamids: no hwservicemanager\n");
        return 1;
    }

    auto ret = sm->get(kFqName, kInstance);
    if (!ret.isOk()) {
        printf("sehcamids: get(%s/%s) failed\n", kFqName, kInstance);
        return 1;
    }
    sp<IBase> svc = ret;
    if (svc == nullptr) {
        printf("sehcamids: %s/%s not registered\n", kFqName, kInstance);
        return 1;
    }

    Parcel data, reply;
    status_t err = data.writeInterfaceToken(kFqName);
    if (err != android::OK) {
        printf("sehcamids: writeInterfaceToken failed: %d\n", err);
        return 1;
    }

    sp<android::hardware::IBinder> binder = android::hardware::toBinder(svc);
    if (binder == nullptr) {
        printf("sehcamids: service has no binder\n");
        return 1;
    }
    err = binder->transact(kSehGetCameraIdList, data, &reply, 0);
    printf("sehcamids: transact=%d\n", err);
    if (err != android::OK) return 1;

    Status st;
    if (android::hardware::readFromParcel(&st, reply) != android::OK || !st.isOk()) {
        printf("sehcamids: HIDL status not ok\n");
        return 1;
    }

    uint32_t status = 0;
    if (reply.readUint32(&status) != android::OK) {
        printf("sehcamids: missing status\n");
        return 1;
    }
    printf("sehcamids: HAL status=%u\n", status);

    size_t parent = 0;
    const hidl_vec<hidl_string>* vec = nullptr;
    if (reply.readBuffer(sizeof(*vec), &parent,
                         reinterpret_cast<const void**>(&vec)) != android::OK ||
        vec == nullptr) {
        printf("sehcamids: missing id vector\n");
        return 1;
    }

    size_t child = 0;
    if (android::hardware::readEmbeddedFromParcel(*vec, reply, parent, 0, &child) !=
        android::OK) {
        printf("sehcamids: cannot map id vector\n");
        return 1;
    }

    printf("sehcamids: count=%zu\n", vec->size());
    for (size_t i = 0; i < vec->size(); i++) {
        // The parcel fixes up each embedded string's buffer pointer; pass the
        // in-parcel element (not a local copy) so the size check works.
        const hidl_string& id = (*vec)[i];
        if (android::hardware::readEmbeddedFromParcel(
                    id, reply, child, i * sizeof(hidl_string)) != android::OK) {
            printf("sehcamids: id[%zu] unreadable\n", i);
            continue;
        }
        printf("sehcamids: id[%zu]=%s\n", i, id.c_str());
    }
    return 0;
}
