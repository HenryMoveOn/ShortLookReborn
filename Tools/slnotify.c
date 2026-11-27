// Posts a Darwin notification, used to exercise the ShortLook test banner:
//   clang -arch arm64e -o /private/var/tmp/slnotify Tools/slnotify.c
//   ldid -S /private/var/tmp/slnotify
//   /private/var/tmp/slnotify com.moveon.shortlookreborn.test
#include <notify.h>
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: slnotify <darwin-notification-name>\n");
        return 2;
    }
    uint32_t status = notify_post(argv[1]);
    printf("notify_post(%s) = %u\n", argv[1], status);
    return status == NOTIFY_STATUS_OK ? 0 : 1;
}
