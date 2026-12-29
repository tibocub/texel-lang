/* Functions whose parameters are written as arrays: C adjusts each to a pointer to the element. */
#include <stdint.h>
#include <stddef.h>

int ap_sum4(const int v[4])
{
    return v[0] + v[1] + v[2] + v[3];
}

void ap_fill(uint8_t out[], size_t n, uint8_t value)
{
    for (size_t i = 0; i < n; i++)
        out[i] = value;
}

int ap_count_nonzero(size_t n, const uint8_t bytes[n])
{
    int c = 0;
    for (size_t i = 0; i < n; i++)
        c += bytes[i] != 0;
    return c;
}

int ap_sum_rows(const int m[][2], int rows)
{
    int s = 0;
    for (int i = 0; i < rows; i++)
        s += m[i][0] * 10 + m[i][1];
    return s;
}
