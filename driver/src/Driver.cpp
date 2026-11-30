#include "DeviceList.hpp"
#include "RingBuffer.hpp"

#include <aspl/Driver.hpp>

#include <CoreAudio/AudioServerPlugIn.h>
#include <dispatch/dispatch.h>

#include <map>
#include <mutex>

namespace {

// Custom property on the plugin object: the device list as text
// (see DeviceList.hpp). The app writes it; the driver applies and persists it.
constexpr AudioObjectPropertySelector kDeviceListProperty = 'pbdl';
constexpr const char* kStorageKey = "devices";
constexpr uint32_t kRingCapacityFrames = 65536;

std::string ToStdString(CFStringRef str)
{
    if (!str) {
        return {};
    }
    const CFIndex maxSize =
        CFStringGetMaximumSizeForEncoding(CFStringGetLength(str), kCFStringEncodingUTF8) + 1;
    std::string out(size_t(maxSize), '\0');
    if (!CFStringGetCString(str, out.data(), maxSize, kCFStringEncodingUTF8)) {
        return {};
    }
    out.resize(strlen(out.c_str()));
    return out;
}

// What clients play into the device's output comes back on its input.
class LoopbackHandler : public aspl::IORequestHandler
{
public:
    explicit LoopbackHandler(uint32_t channels)
        : ring_(channels, kRingCapacityFrames)
    {
    }

    void OnWriteMixedOutput(const std::shared_ptr<aspl::Stream>&,
        Float64,
        Float64 timestamp,
        const void* bytes,
        UInt32 bytesCount) override
    {
        ring_.Write(static_cast<const float*>(bytes),
            bytesCount / (sizeof(float) * ring_.Channels()), int64_t(timestamp));
    }

    void OnReadClientInput(const std::shared_ptr<aspl::Client>&,
        const std::shared_ptr<aspl::Stream>&,
        Float64,
        Float64 timestamp,
        void* bytes,
        UInt32 bytesCount) override
    {
        ring_.Read(static_cast<float*>(bytes),
            bytesCount / (sizeof(float) * ring_.Channels()), int64_t(timestamp));
    }

private:
    RingBuffer ring_;
};

std::shared_ptr<aspl::Device> MakeDevice(const std::shared_ptr<aspl::Context>& context,
    const DeviceSpec& spec)
{
    aspl::DeviceParameters params;
    params.Name = spec.name;
    params.Manufacturer = "Patchbay";
    params.DeviceUID = spec.uid;
    params.ModelUID = "local.patchbay.loopback";
    params.SampleRate = spec.sampleRate;
    params.ChannelCount = spec.channels;
    params.EnableMixing = true;
    params.CanBeDefaultForSystemSounds = false;

    auto device = std::make_shared<aspl::Device>(context, params);

    aspl::StreamParameters stream;
    stream.Format.mSampleRate = spec.sampleRate;
    stream.Format.mFormatID = kAudioFormatLinearPCM;
    stream.Format.mFormatFlags = kAudioFormatFlagIsFloat |
                                 kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    stream.Format.mBitsPerChannel = 32;
    stream.Format.mChannelsPerFrame = spec.channels;
    stream.Format.mBytesPerFrame = spec.channels * sizeof(float);
    stream.Format.mFramesPerPacket = 1;
    stream.Format.mBytesPerPacket = stream.Format.mBytesPerFrame;

    // No volume or mute controls: apps that "auto-adjust microphone level"
    // must not be able to change what the routing produces.
    stream.Direction = aspl::Direction::Input;
    device->AddStreamAsync(stream);
    stream.Direction = aspl::Direction::Output;
    device->AddStreamAsync(stream);

    device->SetIOHandler(std::make_shared<LoopbackHandler>(spec.channels));

    return device;
}

class PatchbayPlugin : public aspl::Plugin
{
public:
    PatchbayPlugin(std::shared_ptr<aspl::Context> context,
        const aspl::PluginParameters& params)
        : aspl::Plugin(context, params)
        , context_(std::move(context))
        , queue_(dispatch_queue_create("local.patchbay.driver.config", DISPATCH_QUEUE_SERIAL))
    {
        RegisterCustomProperty(kDeviceListProperty,
            std::function<CFStringRef()>([this] { return CopyDeviceList(); }),
            std::function<void(CFStringRef)>([this](CFStringRef v) { OnSetDeviceList(v); }));
    }

    void SetStorage(std::shared_ptr<aspl::Storage> storage)
    {
        storage_ = std::move(storage);
    }

    void LoadFromStorage()
    {
        if (!storage_) {
            return;
        }
        const auto [text, ok] = storage_->ReadString(kStorageKey);
        if (ok) {
            Apply(ParseDeviceList(text), false);
        }
    }

private:
    struct Entry
    {
        DeviceSpec spec;
        std::shared_ptr<aspl::Device> device;
    };

    CFStringRef CopyDeviceList() const
    {
        std::lock_guard lock(mutex_);
        std::vector<DeviceSpec> specs;
        for (const auto& uid : order_) {
            specs.push_back(entries_.at(uid).spec);
        }
        return CFStringCreateWithCString(
            kCFAllocatorDefault, FormatDeviceList(specs).c_str(), kCFStringEncodingUTF8);
    }

    // Called by the HAL inside SetPropertyData. Device list changes notify the
    // HAL, so they run after this call returns.
    void OnSetDeviceList(CFStringRef value)
    {
        // Oversized input is ignored outright: nothing is applied or persisted.
        if (!value || size_t(CFStringGetLength(value)) > kMaxListBytes) {
            return;
        }
        auto* specs = new std::vector<DeviceSpec>(ParseDeviceList(ToStdString(value)));
        dispatch_async(queue_, ^{
            Apply(*specs, true);
            delete specs;
        });
    }

    void Apply(const std::vector<DeviceSpec>& specs, bool persist)
    {
        std::vector<std::shared_ptr<aspl::Device>> toRemove;
        std::vector<std::shared_ptr<aspl::Device>> toAdd;

        {
            std::lock_guard lock(mutex_);

            std::map<std::string, Entry> next;
            std::vector<std::string> order;

            for (const auto& spec : specs) {
                auto old = entries_.find(spec.uid);
                if (old != entries_.end() && old->second.spec == spec) {
                    next[spec.uid] = old->second;
                    entries_.erase(old);
                } else {
                    Entry entry { spec, MakeDevice(context_, spec) };
                    toAdd.push_back(entry.device);
                    next[spec.uid] = entry;
                }
                order.push_back(spec.uid);
            }

            for (const auto& [uid, entry] : entries_) {
                toRemove.push_back(entry.device);
            }

            entries_ = std::move(next);
            order_ = std::move(order);
        }

        // A changed device keeps its UID, so the old one must go first.
        for (const auto& device : toRemove) {
            RemoveDevice(device);
        }
        for (const auto& device : toAdd) {
            AddDevice(device);
        }

        if (persist && storage_) {
            storage_->WriteString(kStorageKey, FormatDeviceList(specs));
        }
    }

    const std::shared_ptr<aspl::Context> context_;
    std::shared_ptr<aspl::Storage> storage_;
    dispatch_queue_t queue_;
    mutable std::mutex mutex_;
    std::map<std::string, Entry> entries_;
    std::vector<std::string> order_;
};

// The HAL calls into the driver (for example StopIO on a device that is being
// removed while an app still uses it) before it has finished handling an
// earlier notification. A synchronous PropertiesChanged from inside such a call
// deadlocks the whole audio service, so notifications are delivered later.
AudioServerPlugInHostRef gRealHost = nullptr;
dispatch_queue_t gNotifyQueue = nullptr;

OSStatus AsyncPropertiesChanged(AudioServerPlugInHostRef,
    AudioObjectID objectID,
    UInt32 count,
    const AudioObjectPropertyAddress* addresses)
{
    auto* copy = new std::vector<AudioObjectPropertyAddress>(addresses, addresses + count);
    dispatch_async(gNotifyQueue, ^{
        gRealHost->PropertiesChanged(gRealHost, objectID, UInt32(copy->size()), copy->data());
        delete copy;
    });
    return kAudioHardwareNoError;
}

OSStatus ForwardCopyFromStorage(AudioServerPlugInHostRef, CFStringRef key, CFPropertyListRef* out)
{
    return gRealHost->CopyFromStorage(gRealHost, key, out);
}

OSStatus ForwardWriteToStorage(AudioServerPlugInHostRef, CFStringRef key, CFPropertyListRef data)
{
    return gRealHost->WriteToStorage(gRealHost, key, data);
}

OSStatus ForwardDeleteFromStorage(AudioServerPlugInHostRef, CFStringRef key)
{
    return gRealHost->DeleteFromStorage(gRealHost, key);
}

OSStatus ForwardRequestConfigurationChange(AudioServerPlugInHostRef,
    AudioObjectID deviceID,
    UInt64 action,
    void* info)
{
    return gRealHost->RequestDeviceConfigurationChange(gRealHost, deviceID, action, info);
}

const AudioServerPlugInHostInterface gAsyncHost = {
    AsyncPropertiesChanged,
    ForwardCopyFromStorage,
    ForwardWriteToStorage,
    ForwardDeleteFromStorage,
    ForwardRequestConfigurationChange,
};

class InitHandler : public aspl::DriverRequestHandler
{
public:
    InitHandler(std::shared_ptr<aspl::Context> context, std::shared_ptr<PatchbayPlugin> plugin)
        : context_(std::move(context))
        , plugin_(std::move(plugin))
    {
    }

    // The host, and with it storage, only exists from this point on.
    OSStatus OnInitialize() override
    {
        gRealHost = context_->Host.load();
        gNotifyQueue = dispatch_queue_create("local.patchbay.driver.notify", DISPATCH_QUEUE_SERIAL);
        context_->Host = &gAsyncHost;

        plugin_->LoadFromStorage();
        return kAudioHardwareNoError;
    }

private:
    const std::shared_ptr<aspl::Context> context_;
    const std::shared_ptr<PatchbayPlugin> plugin_;
};

std::shared_ptr<aspl::Driver> CreateDriver()
{
    auto context = std::make_shared<aspl::Context>();

    aspl::PluginParameters pluginParams;
    pluginParams.Manufacturer = "Patchbay";

    auto plugin = std::make_shared<PatchbayPlugin>(context, pluginParams);
    auto storage = std::make_shared<aspl::Storage>(context);
    plugin->SetStorage(storage);

    auto driver = std::make_shared<aspl::Driver>(context, plugin, storage);
    driver->SetDriverHandler(std::make_shared<InitHandler>(context, plugin));

    return driver;
}

} // namespace

extern "C" void* PatchbayEntryPoint(CFAllocatorRef, CFUUIDRef typeUUID)
{
    if (!CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) {
        return nullptr;
    }

    static std::shared_ptr<aspl::Driver> driver = CreateDriver();

    return driver->GetReference();
}
