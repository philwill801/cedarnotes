#include <fcntl.h>
#include <unistd.h>

/* Pre-main diagnostic: writes a line to a fixed path as early as the loader
   lets us run. If this file exists but launch.log does not, the hang is
   between dyld init and the SwiftUI app init. */
__attribute__((constructor))
static void cedar_premain(void) {
    int fd = open("/tmp/cedarnotes-premain.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        const char msg[] = "premain constructor reached\n";
        (void)!write(fd, msg, sizeof(msg) - 1);
        close(fd);
    }
}
