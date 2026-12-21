/* Allocates and touches memory for ever: ended by the kernel's OOM killer at memory.max. */
#include <stdlib.h>
#include <string.h>

int main(void) {
    for (;;) {
        char *p = malloc(1 << 20);
        if (p) memset(p, 1, 1 << 20);
    }
}
