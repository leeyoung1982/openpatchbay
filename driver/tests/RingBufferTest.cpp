#include "../src/RingBuffer.hpp"

#include <cstdio>
#include <cstdlib>

#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #cond);  \
            exit(1);                                                         \
        }                                                                    \
    } while (0)

static std::vector<float> Ramp(uint32_t channels, uint32_t frames, float base)
{
    std::vector<float> v(size_t(channels) * frames);
    for (size_t i = 0; i < v.size(); i++) {
        v[i] = base + float(i);
    }
    return v;
}

static bool AllZero(const std::vector<float>& v)
{
    return std::all_of(v.begin(), v.end(), [](float x) { return x == 0.0f; });
}

static void WriteThenRead_RoundTrips()
{
    RingBuffer rb(2, 4096);
    auto in = Ramp(2, 480, 1);
    rb.Write(in.data(), 480, 1000);
    std::vector<float> out(in.size(), -1);
    rb.Read(out.data(), 480, 1000);
    CHECK(out == in);
}

static void ReadWrapsAroundCapacity()
{
    RingBuffer rb(2, 1024);
    auto in = Ramp(2, 300, 1);
    rb.Write(in.data(), 300, 900);
    std::vector<float> out(in.size(), -1);
    rb.Read(out.data(), 300, 900);
    CHECK(out == in);
}

static void ReadBeforeAnyWrite_ReturnsSilence()
{
    RingBuffer rb(2, 1024);
    std::vector<float> out(960, -1);
    rb.Read(out.data(), 480, 0);
    CHECK(AllZero(out));
}

static void ReadAfterWriterStops_ReturnsSilence()
{
    RingBuffer rb(2, 4096);
    auto in = Ramp(2, 480, 1);
    rb.Write(in.data(), 480, 0);
    std::vector<float> out(in.size(), -1);
    rb.Read(out.data(), 480, 48000);
    CHECK(AllZero(out));
    // one full lap later the same slots must not replay
    rb.Read(out.data(), 480, 4096);
    CHECK(AllZero(out));
}

static void GapBetweenWrites_IsSilent()
{
    RingBuffer rb(1, 4096);
    auto in = Ramp(1, 100, 1);
    rb.Write(in.data(), 100, 0);
    rb.Write(in.data(), 100, 300);
    std::vector<float> out(200, -1);
    rb.Read(out.data(), 200, 100);
    CHECK(AllZero(out));
    std::vector<float> first(100, -1);
    rb.Read(first.data(), 100, 0);
    CHECK(first == in);
}

static void WriterJumpInvalidatesOldData()
{
    RingBuffer rb(1, 1024);
    auto in = Ramp(1, 100, 1);
    rb.Write(in.data(), 100, 0);
    rb.Write(in.data(), 100, 1024 * 10 + 50);
    std::vector<float> out(50, -1);
    // slots of the first write are still physically present but out of range
    rb.Read(out.data(), 50, 1024 * 10);
    CHECK(AllZero(out));
}

static void TwoReadersGetSameData()
{
    RingBuffer rb(2, 4096);
    auto in = Ramp(2, 256, 1);
    rb.Write(in.data(), 256, 512);
    std::vector<float> a(in.size(), -1), b(in.size(), -1);
    rb.Read(a.data(), 256, 512);
    rb.Read(b.data(), 256, 512);
    CHECK(a == in);
    CHECK(b == in);
}

static void WriteLargerThanCapacity_KeepsTail()
{
    RingBuffer rb(1, 64);
    auto in = Ramp(1, 100, 1);
    rb.Write(in.data(), 100, 0);
    std::vector<float> out(64, -1);
    rb.Read(out.data(), 64, 36);
    CHECK(std::equal(out.begin(), out.end(), in.begin() + 36));
}

int main()
{
    WriteThenRead_RoundTrips();
    ReadWrapsAroundCapacity();
    ReadBeforeAnyWrite_ReturnsSilence();
    ReadAfterWriterStops_ReturnsSilence();
    GapBetweenWrites_IsSilent();
    WriterJumpInvalidatesOldData();
    TwoReadersGetSameData();
    WriteLargerThanCapacity_KeepsTail();
    printf("ring buffer tests: PASS\n");
    return 0;
}
