#include <DriverKit/DriverKit.h>
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/OSData.h>
#include "HOSUSBDriver.h"
#include "HOSUSBUserClient.h"

struct HOSUSBUserClient_IVars {
    HOSUSBDriver *driver;
};

bool HOSUSBUserClient::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(HOSUSBUserClient_IVars, 1);
    return ivars != nullptr;
}

void HOSUSBUserClient::free()
{
    IOSafeDeleteNULL(ivars, HOSUSBUserClient_IVars, 1);
    super::free();
}

kern_return_t IMPL(HOSUSBUserClient, Start)
{
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess) return result;
    auto driver = OSDynamicCast(HOSUSBDriver, provider);
    if (!driver) return kIOReturnUnsupported;
    IODispatchQueue *queue = nullptr;
    result = driver->CopyDispatchQueue(kIOServiceDefaultQueueName, &queue);
    if (result != kIOReturnSuccess) return result;
    // Both lifetime notifications and external calls share the USB callback queue.
    result = SetDispatchQueue(kIOServiceDefaultQueueName, queue);
    if (result == kIOReturnSuccess)
        result = SetDispatchQueue(kIOUserClientQueueNameExternalMethod, queue);
    queue->release();
    if (result != kIOReturnSuccess) return result;
    ivars->driver = driver;
    driver->retain();
    return kIOReturnSuccess;
}

kern_return_t IMPL(HOSUSBUserClient, Stop)
{
    if (ivars->driver) {
        ivars->driver->ClientClosed(this);
        OSSafeReleaseNULL(ivars->driver);
    }
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t HOSUSBUserClient::ExternalMethod(uint64_t selector,
    IOUserClientMethodArguments *arguments, const IOUserClientMethodDispatch *dispatch,
    OSObject *target, void *reference)
{
    if (!ivars->driver) return kIOReturnOffline;
    if (!arguments || arguments->completion || arguments->structureInputDescriptor ||
        arguments->structureOutputDescriptor || arguments->scalarOutputCount ||
        (arguments->structureInput && arguments->structureInput->getLength()))
        return kIOReturnBadArgument;
    switch (selector) {
    case HOSUSBSelectorGetSnapshot: {
        if (arguments->scalarInputCount ||
            arguments->structureOutputMaximumSize != sizeof(HOSUSBSnapshot))
            return kIOReturnBadArgument;
        HOSUSBSnapshot snapshot = {};
        kern_return_t result = ivars->driver->CopySnapshot(&snapshot);
        if (result != kIOReturnSuccess) return result;
        arguments->structureOutput = OSData::withBytes(&snapshot, sizeof(snapshot));
        return arguments->structureOutput ? kIOReturnSuccess : kIOReturnNoMemory;
    }
    case HOSUSBSelectorSetLED:
        if (arguments->scalarInputCount != 1 || !arguments->scalarInput ||
            arguments->structureOutputMaximumSize != 0)
            return kIOReturnBadArgument;
        return ivars->driver->SetLED(arguments->scalarInput[0]);
    default:
        return kIOReturnUnsupported;
    }
}
