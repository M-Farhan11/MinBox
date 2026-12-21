/* Bug: the sum has only 32 bits. Tests 1 and 2 pass, test 3 overflows. */
#include <stdio.h>

int main(void) {
    int n;
    long long x;
    unsigned int sum = 0;
    scanf("%d", &n);
    while (n-- > 0 && scanf("%lld", &x) == 1) sum += (unsigned int)x;
    printf("%d\n", (int)sum);
    return 0;
}
