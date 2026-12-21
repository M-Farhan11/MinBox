/* Every process forks for ever: refused at pids.max. Run this ONLY through `minibox judge`. */
#include <unistd.h>

int main(void) {
    for (;;) fork();
}
