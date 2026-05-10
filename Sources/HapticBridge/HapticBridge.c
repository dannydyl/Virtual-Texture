#include "HapticBridge.h"

#include <dlfcn.h>
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

typedef CFTypeRef (*MTActuatorCreateFromDeviceID_t)(uint64_t);
typedef int32_t   (*MTActuatorOpen_t)(CFTypeRef);
typedef int32_t   (*MTActuatorClose_t)(CFTypeRef);
typedef int32_t   (*MTActuatorActuate_t)(CFTypeRef, int32_t, uint32_t, float, float);

static MTActuatorCreateFromDeviceID_t pMTCreate = NULL;
static MTActuatorOpen_t               pMTOpen   = NULL;
static MTActuatorClose_t              pMTClose  = NULL;
static MTActuatorActuate_t            pMTAct    = NULL;

static void *g_dl = NULL;
static CFTypeRef g_actuator = NULL;

static const char *kFrameworkPath =
    "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport";

static bool resolve_symbols(void) {
    if (g_dl) return true;
    g_dl = dlopen(kFrameworkPath, RTLD_LAZY);
    if (!g_dl) {
        fprintf(stderr, "[HapticBridge] dlopen failed: %s\n", dlerror());
        return false;
    }
    pMTCreate = (MTActuatorCreateFromDeviceID_t)dlsym(g_dl, "MTActuatorCreateFromDeviceID");
    pMTOpen   = (MTActuatorOpen_t)              dlsym(g_dl, "MTActuatorOpen");
    pMTClose  = (MTActuatorClose_t)             dlsym(g_dl, "MTActuatorClose");
    pMTAct    = (MTActuatorActuate_t)           dlsym(g_dl, "MTActuatorActuate");
    if (!pMTCreate || !pMTOpen || !pMTClose || !pMTAct) {
        fprintf(stderr, "[HapticBridge] symbol resolution failed\n");
        return false;
    }
    return true;
}

static uint64_t find_builtin_actuator_device_id(void) {
    uint64_t found = 0;
    io_iterator_t iter = IO_OBJECT_NULL;
    CFMutableDictionaryRef matching = IOServiceMatching("AppleMultitouchDevice");
    if (!matching) return 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        return 0;
    }
    io_object_t service = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef builtIn  = IORegistryEntryCreateCFProperty(service, CFSTR("MT Built-In"),       kCFAllocatorDefault, 0);
        CFTypeRef actuates = IORegistryEntryCreateCFProperty(service, CFSTR("ActuationSupported"), kCFAllocatorDefault, 0);
        CFTypeRef mtIDRef  = IORegistryEntryCreateCFProperty(service, CFSTR("Multitouch ID"),     kCFAllocatorDefault, 0);

        bool isBuiltIn = builtIn  && CFGetTypeID(builtIn)  == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)builtIn);
        bool hasAct    = actuates && CFGetTypeID(actuates) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)actuates);

        if (isBuiltIn && hasAct && mtIDRef && CFGetTypeID(mtIDRef) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)mtIDRef, kCFNumberSInt64Type, &found);
        }

        if (builtIn)  CFRelease(builtIn);
        if (actuates) CFRelease(actuates);
        if (mtIDRef)  CFRelease(mtIDRef);
        IOObjectRelease(service);
        if (found) break;
    }
    IOObjectRelease(iter);
    return found;
}

bool haptic_bridge_init(void) {
    if (g_actuator) return true;
    if (!resolve_symbols()) return false;

    uint64_t devID = find_builtin_actuator_device_id();
    if (devID == 0) {
        fprintf(stderr, "[HapticBridge] no built-in trackpad with actuator found\n");
        return false;
    }
    fprintf(stderr, "[HapticBridge] using device id %llu\n", (unsigned long long)devID);

    g_actuator = pMTCreate(devID);
    if (!g_actuator) {
        fprintf(stderr, "[HapticBridge] MTActuatorCreateFromDeviceID returned NULL\n");
        return false;
    }
    return true;
}

void haptic_bridge_shutdown(void) {
    if (g_actuator) {
        CFRelease(g_actuator);
        g_actuator = NULL;
    }
}

bool haptic_bridge_is_ready(void) {
    return g_actuator != NULL;
}

void haptic_bridge_actuate_full(int32_t actuationID, uint32_t arg1, float arg2, float arg3) {
    if (!g_actuator) return;
    pMTOpen(g_actuator);
    pMTAct(g_actuator, actuationID, arg1, arg2, arg3);
    pMTClose(g_actuator);
}

void haptic_bridge_actuate(int32_t actuationID) {
    haptic_bridge_actuate_full(actuationID, 0, 0.0f, 2.0f);
}
