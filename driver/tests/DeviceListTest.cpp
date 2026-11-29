#include "../src/DeviceList.hpp"

#include <cstdio>
#include <cstdlib>

#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #cond);  \
            exit(1);                                                         \
        }                                                                    \
    } while (0)

static void RoundTrips()
{
    std::vector<DeviceSpec> specs = {
        { "uid-a", "58A Mono", 2, 48000 },
        { "uid-b", "会议 混音", 16, 96000 },
    };
    CHECK(ParseDeviceList(FormatDeviceList(specs)) == specs);
}

static void EmptyTextIsEmptyList()
{
    CHECK(ParseDeviceList("").empty());
}

static void SkipsInvalidLines()
{
    const std::string text =
        "ok\tGood\t2\t48000\n"
        "missing-fields\tName\t2\n"
        "zero-ch\tName\t0\t48000\n"
        "too-many-ch\tName\t17\t48000\n"
        "bad-rate\tName\t2\t22050\n"
        "not-a-number\tName\ttwo\t48000\n"
        "\tNoUid\t2\t48000\n"
        "no-name\t\t2\t48000\n";
    const auto specs = ParseDeviceList(text);
    CHECK(specs.size() == 1);
    CHECK(specs[0].uid == "ok");
}

static void SkipsDuplicateUid()
{
    const auto specs = ParseDeviceList("a\tFirst\t2\t48000\na\tSecond\t2\t48000\n");
    CHECK(specs.size() == 1);
    CHECK(specs[0].name == "First");
}

static void CapsDeviceCount()
{
    std::string text;
    for (int i = 0; i < 100; i++) {
        text += "uid-" + std::to_string(i) + "\tName\t2\t48000\n";
    }
    CHECK(ParseDeviceList(text).size() == kMaxDevices);
}

static void SkipsOverlongFields()
{
    const std::string big(kMaxFieldBytes + 1, 'x');
    CHECK(ParseDeviceList(big + "\tName\t2\t48000\n").empty());
    CHECK(ParseDeviceList("uid\t" + big + "\t2\t48000\n").empty());
}

int main()
{
    CapsDeviceCount();
    SkipsOverlongFields();
    RoundTrips();
    EmptyTextIsEmptyList();
    SkipsInvalidLines();
    SkipsDuplicateUid();
    printf("device list tests: PASS\n");
    return 0;
}
