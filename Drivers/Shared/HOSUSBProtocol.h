#ifndef HOS_USB_PROTOCOL_H
#define HOS_USB_PROTOCOL_H

#include <stdint.h>
#include <stddef.h>

#define HOS_USB_SERVICE_NAME "HOSUSBDriver"
#define HOS_USB_PROTOCOL_VERSION 1u
#define HOS_USB_REPORT_SIZE 32u
#define HOS_USB_SNAPSHOT_SIZE 72u

enum {
    HOSUSBSelectorGetSnapshot = 0,
    HOSUSBSelectorSetLED = 1,
    HOSUSBFlagConnected = 1u << 0,
    HOSUSBFlagReportValid = 1u << 1,
    HOSUSBFlagClientConnected = 1u << 2,
    HOSUSBClearLEDs = 186,
};

// Fixed-size, naturally aligned ABI shared by the arm64 app and DriverKit process.
// Selector 0: no input, exactly this structure as output.
// Selector 1: one uint64 scalar LED command (100...163 or 186), no output.
// sequence changes only for valid, non-clock board reports. status and outputStatus
// are IOReturns; an LED failure must not invalidate a valid input report.
// timestamp is the USB completion timestamp in mach absolute time units.
typedef struct HOSUSBSnapshot {
    uint32_t version;
    uint32_t size;
    uint64_t sequence;
    int32_t status;
    uint32_t flags;
    uint32_t reportLength;
    int32_t outputStatus;
    uint8_t report[HOS_USB_REPORT_SIZE];
    uint64_t timestamp;
} HOSUSBSnapshot;

#if defined(__cplusplus)
static_assert(sizeof(HOSUSBSnapshot) == HOS_USB_SNAPSHOT_SIZE, "HOS USB ABI size");
static_assert(offsetof(HOSUSBSnapshot, sequence) == 8, "HOS USB sequence offset");
static_assert(offsetof(HOSUSBSnapshot, status) == 16, "HOS USB status offset");
static_assert(offsetof(HOSUSBSnapshot, flags) == 20, "HOS USB flags offset");
static_assert(offsetof(HOSUSBSnapshot, reportLength) == 24, "HOS USB length offset");
static_assert(offsetof(HOSUSBSnapshot, outputStatus) == 28, "HOS USB output status offset");
static_assert(offsetof(HOSUSBSnapshot, report) == 32, "HOS USB report offset");
static_assert(offsetof(HOSUSBSnapshot, timestamp) == 64, "HOS USB timestamp offset");
#elif defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(sizeof(HOSUSBSnapshot) == HOS_USB_SNAPSHOT_SIZE, "HOS USB ABI size");
#endif

#endif
