#include <DriverKit/DriverKit.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/IOUserClient.h>
#include <DriverKit/OSAction.h>
#include <USBDriverKit/AppleUSBDescriptorParsing.h>
#include <USBDriverKit/IOUSBHostInterface.h>
#include <string.h>
#include "HOSUSBDriver.h"
#include "HOSUSBUserClient.h"

struct HOSUSBDriver_IVars {
    IOUSBHostInterface *interface;
    IOUSBHostPipe *input;
    IOBufferMemoryDescriptor *inputBuffer;
    IOBufferMemoryDescriptor *outputBuffer;
    OSAction *readAction;
    OSAction *writeAction;
    IOUserClient *client; // Weak: the user client retains its provider until Stop.
    uint8_t *inputBytes;
    uint8_t *outputBytes;
    uint8_t interfaceNumber;
    bool open;
    bool running;
    bool clientOpening;
    bool readPending;
    bool readNeedsRecovery;
    bool writePending;
    uint64_t lastWriteTime;
    uint64_t outputGeneration;
    uint64_t pendingWriteGeneration;
    mach_timebase_info_data_t timebase;
    HOSUSBSnapshot snapshot;
};

bool HOSUSBDriver::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(HOSUSBDriver_IVars, 1);
    if (!ivars) return false;
    ivars->snapshot.version = HOS_USB_PROTOCOL_VERSION;
    ivars->snapshot.size = sizeof(HOSUSBSnapshot);
    ivars->snapshot.status = kIOReturnNotReady;
    mach_timebase_info(&ivars->timebase);
    return true;
}

void HOSUSBDriver::free()
{
    // Start failures and normal Stop both retire asynchronous actions before free.
    IOSafeDeleteNULL(ivars, HOSUSBDriver_IVars, 1);
    super::free();
}

kern_return_t IMPL(HOSUSBDriver, Start)
{
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess) return result;
    ivars->interface = OSDynamicCast(IOUSBHostInterface, provider);
    if (!ivars->interface) return kIOReturnUnsupported;
    ivars->interface->retain();
    result = ivars->interface->Open(this, 0, nullptr);
    if (result == kIOReturnSuccess) {
        ivars->open = true;
        result = PrepareUSB();
    }
    if (result == kIOReturnSuccess) {
        ivars->running = true;
        ivars->snapshot.flags = HOSUSBFlagConnected;
        ivars->snapshot.status = kIOReturnSuccess;
        result = SubmitRead();
    }
    if (result == kIOReturnSuccess) result = SetName(HOS_USB_SERVICE_NAME);
    if (result == kIOReturnSuccess) result = RegisterService();
    if (result != kIOReturnSuccess) TeardownUSB();
    return result;
}

kern_return_t HOSUSBDriver::PrepareUSB()
{
    const IOUSBConfigurationDescriptor *configuration = ivars->interface->CopyConfigurationDescriptor();
    if (!configuration) return kIOReturnBadMedia;
    const IOUSBInterfaceDescriptor *descriptor = ivars->interface->GetInterfaceDescriptor(configuration);
    uint8_t endpointAddress = 0;
    unsigned matches = 0;
    if (descriptor && descriptor->bInterfaceClass == 3) {
        ivars->interfaceNumber = descriptor->bInterfaceNumber;
        const IOUSBEndpointDescriptor *endpoint = nullptr;
        while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor,
                    reinterpret_cast<const IOUSBDescriptorHeader *>(endpoint)))) {
            if (IOUSBGetEndpointDirection(endpoint) == kIOUSBEndpointDirectionIn &&
                IOUSBGetEndpointType(endpoint) == kIOUSBEndpointTypeInterrupt &&
                // This arm64 DriverKit target and USB descriptors are little endian.
                (endpoint->wMaxPacketSize & 0x7ff) >= HOS_USB_REPORT_SIZE) {
                endpointAddress = IOUSBGetEndpointAddress(endpoint);
                ++matches;
            }
        }
    }
    IOFree(const_cast<IOUSBConfigurationDescriptor *>(configuration), configuration->wTotalLength);
    // Never assume interface zero or endpoint 0x81. Reject ambiguous interfaces.
    if (matches != 1) return kIOReturnUnsupported;
    kern_return_t result = ivars->interface->CopyPipe(endpointAddress, &ivars->input);
    if (result != kIOReturnSuccess) return result;
    result = ivars->interface->CreateIOBuffer(kIOMemoryDirectionIn, HOS_USB_REPORT_SIZE,
                                            &ivars->inputBuffer);
    if (result != kIOReturnSuccess) return result;
    result = ivars->inputBuffer->SetLength(HOS_USB_REPORT_SIZE);
    if (result != kIOReturnSuccess) return result;
    IOAddressSegment range = {};
    result = ivars->inputBuffer->GetAddressRange(&range);
    if (result != kIOReturnSuccess || range.length < HOS_USB_REPORT_SIZE)
        return result == kIOReturnSuccess ? kIOReturnNoMemory : result;
    ivars->inputBytes = reinterpret_cast<uint8_t *>(range.address);
    result = ivars->interface->CreateIOBuffer(kIOMemoryDirectionOut, 1, &ivars->outputBuffer);
    if (result != kIOReturnSuccess) return result;
    result = ivars->outputBuffer->SetLength(1);
    if (result != kIOReturnSuccess) return result;
    result = ivars->outputBuffer->GetAddressRange(&range);
    if (result != kIOReturnSuccess || range.length < 1)
        return result == kIOReturnSuccess ? kIOReturnNoMemory : result;
    ivars->outputBytes = reinterpret_cast<uint8_t *>(range.address);
    result = CreateActionReadComplete(0, &ivars->readAction);
    if (result != kIOReturnSuccess) return result;
    return CreateActionWriteComplete(0, &ivars->writeAction);
}

kern_return_t HOSUSBDriver::SubmitRead()
{
    if (!ivars->running) return kIOReturnOffline;
    if (ivars->readPending) return kIOReturnBusy;
    // USB interrupt transfers must use a zero timeout.
    kern_return_t result = ivars->input->AsyncIO(ivars->inputBuffer, HOS_USB_REPORT_SIZE,
                                               ivars->readAction, 0);
    if (result != kIOReturnSuccess) {
        ivars->readNeedsRecovery = true;
        ivars->snapshot.status = result;
        ivars->snapshot.flags &= ~HOSUSBFlagReportValid;
        ivars->snapshot.reportLength = 0;
    } else {
        ivars->readPending = true;
        ivars->readNeedsRecovery = false;
    }
    return result;
}

void IMPL(HOSUSBDriver, ReadComplete)
{
    if (action != ivars->readAction) return;
    ivars->readPending = false;
    if (!ivars->running) return;
    if (status != kIOReturnSuccess) {
        ivars->readNeedsRecovery = true;
        ivars->snapshot.status = status;
        ivars->snapshot.flags &= ~HOSUSBFlagReportValid;
        ivars->snapshot.reportLength = 0;
        // Reopening the app user client can recover the pipe; never replay stale state.
        return;
    }
    if (actualByteCount != HOS_USB_REPORT_SIZE) {
        // The USB transfer succeeded and the next read remains active. Invalidate
        // this malformed board snapshot without triggering a transport reconnect.
        ivars->snapshot.status = kIOReturnSuccess;
        ivars->snapshot.flags &= ~HOSUSBFlagReportValid;
        ivars->snapshot.reportLength = 0;
    } else if (ivars->inputBytes[0] != 0xff) {
        memcpy(ivars->snapshot.report, ivars->inputBytes, HOS_USB_REPORT_SIZE);
        ++ivars->snapshot.sequence;
        ivars->snapshot.timestamp = completionTimestamp;
        ivars->snapshot.status = kIOReturnSuccess;
        ivars->snapshot.reportLength = HOS_USB_REPORT_SIZE;
        ivars->snapshot.flags |= HOSUSBFlagReportValid;
    }
    SubmitRead();
}

kern_return_t HOSUSBDriver::CopySnapshot(HOSUSBSnapshot *snapshot)
{
    if (!snapshot) return kIOReturnBadArgument;
    *snapshot = ivars->snapshot;
    return kIOReturnSuccess;
}

kern_return_t HOSUSBDriver::SetLED(uint64_t command)
{
    if (!((command >= 100 && command <= 163) || command == HOSUSBClearLEDs))
        return kIOReturnBadArgument;
    if (!ivars->running || !ivars->open) return kIOReturnOffline;
    if (ivars->writePending) return kIOReturnBusy;
    const uint64_t now = mach_absolute_time();
    if (ivars->lastWriteTime && ivars->timebase.denom) {
        const long double elapsedNs = static_cast<long double>(now - ivars->lastWriteTime) *
            ivars->timebase.numer / ivars->timebase.denom;
        if (elapsedNs < 60000000.0L) return kIOReturnBusy;
    }
    *ivars->outputBytes = static_cast<uint8_t>(command);
    // HID SET_REPORT(Output, report ID 0), directed to the actual matched interface.
    kern_return_t result = ivars->interface->AsyncDeviceRequest(0x21, 0x09, 0x0200,
        ivars->interfaceNumber, 1, ivars->outputBuffer, ivars->writeAction, 500);
    if (result == kIOReturnSuccess) {
        ivars->writePending = true;
        ivars->lastWriteTime = now;
        ivars->pendingWriteGeneration = ++ivars->outputGeneration;
    } else {
        ivars->snapshot.outputStatus = result;
    }
    return result;
}

void IMPL(HOSUSBDriver, WriteComplete)
{
    if (!ivars->running || action != ivars->writeAction) return;
    ivars->writePending = false;
    // A synchronous connection/close clear may have completed after this write.
    if (ivars->pendingWriteGeneration != ivars->outputGeneration) return;
    ivars->snapshot.outputStatus = status != kIOReturnSuccess ? status :
        (bytesTransferred == 1 ? kIOReturnSuccess : kIOReturnUnderrun);
}

void HOSUSBDriver::ClearLEDsBestEffort()
{
    if (!ivars->open || !ivars->interface || !ivars->outputBytes) return;
    if (ivars->lastWriteTime && ivars->timebase.denom) {
        const long double elapsedNs = static_cast<long double>(mach_absolute_time() - ivars->lastWriteTime) *
            ivars->timebase.numer / ivars->timebase.denom;
        if (elapsedNs < 60000000.0L) {
            // Only connection/teardown waits, on the dext queue. This never sleeps
            // the application's main thread, and is bounded to 60 milliseconds.
            const unsigned remainingMs = static_cast<unsigned>((60000000.0L - elapsedNs) / 1000000.0L) + 1;
            IOSleep(remainingMs > 60 ? 60 : remainingMs);
        }
    }
    // A separate buffer cannot race a still-completing asynchronous LED request.
    // This bounded operation is used only at connection/teardown, never per poll.
    IOBufferMemoryDescriptor *buffer = nullptr;
    const kern_return_t allocationResult =
        ivars->interface->CreateIOBuffer(kIOMemoryDirectionOut, 1, &buffer);
    if (allocationResult != kIOReturnSuccess) {
        ivars->snapshot.outputStatus = allocationResult;
        return;
    }
    IOAddressSegment range = {};
    kern_return_t bufferResult = buffer->SetLength(1);
    if (bufferResult == kIOReturnSuccess) bufferResult = buffer->GetAddressRange(&range);
    if (bufferResult == kIOReturnSuccess && range.length >= 1) {
        *reinterpret_cast<uint8_t *>(range.address) = HOSUSBClearLEDs;
        uint16_t transferred = 0;
        // Allow a prior asynchronous command's 500ms timeout plus 250ms for clear.
        const kern_return_t result = ivars->interface->DeviceRequest(0x21, 0x09, 0x0200,
            ivars->interfaceNumber, 1, buffer, &transferred, 750);
        ++ivars->outputGeneration;
        ivars->snapshot.outputStatus = result != kIOReturnSuccess ? result :
            (transferred == 1 ? kIOReturnSuccess : kIOReturnUnderrun);
        ivars->lastWriteTime = mach_absolute_time();
    } else {
        ivars->snapshot.outputStatus = bufferResult == kIOReturnSuccess ? kIOReturnNoMemory : bufferResult;
    }
    buffer->release();
}

kern_return_t IMPL(HOSUSBDriver, NewUserClient)
{
    if (!userClient || type != 0) return kIOReturnBadArgument;
    *userClient = nullptr;
    if (!ivars->running) return kIOReturnOffline;
    if (ivars->client || ivars->clientOpening) return kIOReturnExclusiveAccess;
    ivars->clientOpening = true;
    IOService *service = nullptr;
    kern_return_t result = Create(this, "UserClientProperties", &service);
    ivars->clientOpening = false;
    if (result != kIOReturnSuccess) return result;
    auto client = OSDynamicCast(HOSUSBUserClient, service);
    if (!client) {
        service->Terminate(0);
        service->release();
        return kIOReturnUnsupported;
    }
    ivars->client = client;
    ivars->snapshot.flags |= HOSUSBFlagClientConnected;
    if (!ivars->readPending) {
        kern_return_t readResult = kIOReturnSuccess;
        if (ivars->readNeedsRecovery) readResult = ivars->input->ClearStall(true);
        if (readResult == kIOReturnSuccess) readResult = SubmitRead();
        ivars->snapshot.status = readResult;
    }
    ClearLEDsBestEffort();
    *userClient = client;
    return kIOReturnSuccess;
}

void HOSUSBDriver::ClientClosed(IOUserClient *client)
{
    if (client != ivars->client) return;
    ivars->client = nullptr;
    ivars->snapshot.flags &= ~HOSUSBFlagClientConnected;
    if (ivars->running) ClearLEDsBestEffort();
}

void HOSUSBDriver::TeardownUSB()
{
    ivars->running = false; // Completion callbacks must never rearm during teardown.
    ivars->readPending = false;
    ivars->snapshot.status = kIOReturnOffline;
    ivars->snapshot.flags = 0;
    ivars->snapshot.reportLength = 0;
    if (ivars->input) ivars->input->Abort(0, kIOReturnAborted, nullptr);
    if (ivars->open) {
        ivars->interface->AbortDeviceRequests(0, kIOReturnAborted);
        ClearLEDsBestEffort();
        ivars->interface->Close(this, 0);
        ivars->open = false;
    }
    // Cancel stops queued callbacks. Buffers remain retained until cancellation
    // confirms no callback is using them, independently of the driver's lifetime.
    OSAction *readAction = ivars->readAction;
    IOBufferMemoryDescriptor *inputBuffer = ivars->inputBuffer;
    ivars->readAction = nullptr;
    ivars->inputBuffer = nullptr;
    if (readAction) {
        readAction->Cancel(^{
            if (inputBuffer) inputBuffer->release();
            readAction->release();
        });
    } else if (inputBuffer) inputBuffer->release();
    OSAction *writeAction = ivars->writeAction;
    IOBufferMemoryDescriptor *outputBuffer = ivars->outputBuffer;
    ivars->writeAction = nullptr;
    ivars->outputBuffer = nullptr;
    if (writeAction) {
        writeAction->Cancel(^{
            if (outputBuffer) outputBuffer->release();
            writeAction->release();
        });
    } else if (outputBuffer) outputBuffer->release();
    OSSafeReleaseNULL(ivars->input);
    OSSafeReleaseNULL(ivars->interface);
    ivars->inputBytes = nullptr;
    ivars->outputBytes = nullptr;
}

kern_return_t IMPL(HOSUSBDriver, Stop)
{
    TeardownUSB();
    return Stop(provider, SUPERDISPATCH);
}
