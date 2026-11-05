#include <stdio.h>
#include <string.h>
#ifndef VERSION
#error VERSION is required
#endif
int main(int argc, char **argv) {
    puts(VERSION); fflush(stdout);
    if (argc == 2 && strcmp(argv[1], "wait") == 0) {
        if (getchar() == EOF) return 1;
        puts(VERSION);
    }
    return 0;
}
