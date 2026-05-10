#ifndef HAPTIC_BRIDGE_H
#define HAPTIC_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

bool haptic_bridge_init(void);
void haptic_bridge_shutdown(void);
bool haptic_bridge_is_ready(void);

void haptic_bridge_actuate(int32_t actuationID);
void haptic_bridge_actuate_full(int32_t actuationID, uint32_t arg1, float arg2, float arg3);

#ifdef __cplusplus
}
#endif

#endif
