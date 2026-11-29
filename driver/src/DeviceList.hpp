#pragma once

#include <cstdint>
#include <sstream>
#include <string>
#include <vector>

// The device list travels between the app and the driver, and into the
// driver's persistent storage, as text: one device per line,
// "uid<TAB>name<TAB>channels<TAB>sampleRate".
struct DeviceSpec
{
    std::string uid;
    std::string name;
    uint32_t channels = 2;
    uint32_t sampleRate = 48000;

    bool operator==(const DeviceSpec& o) const
    {
        return uid == o.uid && name == o.name && channels == o.channels &&
               sampleRate == o.sampleRate;
    }
};

inline bool IsSupportedSampleRate(uint32_t rate)
{
    return rate == 44100 || rate == 48000 || rate == 96000;
}

// Invalid lines are skipped; a later line with a duplicate uid is skipped.
inline std::vector<DeviceSpec> ParseDeviceList(const std::string& text)
{
    std::vector<DeviceSpec> result;
    std::istringstream lines(text);
    std::string line;

    while (std::getline(lines, line)) {
        std::vector<std::string> fields;
        std::istringstream cols(line);
        std::string field;
        while (std::getline(cols, field, '\t')) {
            fields.push_back(field);
        }
        if (fields.size() != 4 || fields[0].empty() || fields[1].empty()) {
            continue;
        }

        DeviceSpec spec;
        spec.uid = fields[0];
        spec.name = fields[1];
        char* end = nullptr;
        const unsigned long channels = strtoul(fields[2].c_str(), &end, 10);
        if (*end != '\0' || channels < 1 || channels > 16) {
            continue;
        }
        const unsigned long rate = strtoul(fields[3].c_str(), &end, 10);
        if (*end != '\0' || !IsSupportedSampleRate(uint32_t(rate))) {
            continue;
        }
        spec.channels = uint32_t(channels);
        spec.sampleRate = uint32_t(rate);

        bool duplicate = false;
        for (const auto& other : result) {
            duplicate = duplicate || other.uid == spec.uid;
        }
        if (!duplicate) {
            result.push_back(spec);
        }
    }

    return result;
}

inline std::string FormatDeviceList(const std::vector<DeviceSpec>& specs)
{
    std::string text;
    for (const auto& spec : specs) {
        text += spec.uid + "\t" + spec.name + "\t" + std::to_string(spec.channels) +
                "\t" + std::to_string(spec.sampleRate) + "\n";
    }
    return text;
}
