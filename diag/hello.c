#include <stdio.h>
int main(void) {
#if defined(__arm64__) || defined(__aarch64__)
    printf("probe alive (arm64 slice)\n");
#else
    printf("probe alive (x86_64 slice)\n");
#endif
    fflush(stdout);
    return 0;
}
