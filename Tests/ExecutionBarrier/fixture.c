#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "wait") == 0) {
        puts("ready"); fflush(stdout);
        return getchar() == EOF ? 1 : 0;
    }
    return 0;
}
