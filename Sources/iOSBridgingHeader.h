#import "StockfishBridge.h"

#if HOS_USB_DRIVER
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#include "../Drivers/Shared/HOSUSBProtocol.h"
static const IOReturn HOSUSBClientBusy = kIOReturnBusy;
#endif
