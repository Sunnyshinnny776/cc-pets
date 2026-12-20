// Hold a real BSD file lock until signalled or while an isolated child runs.
#include <sys/file.h>
#include <sys/wait.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int lock = open(argv[1], O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) < 0) return 1;
    if (!strcmp(argv[2], "--")) {
        if (argc < 4) return 2;
        pid_t child = fork();
        if (child < 0) return 1;
        if (!child) {
            execv(argv[3], argv + 3);
            _exit(127);
        }
        int status;
        while (waitpid(child, &status, 0) < 0)
            if (errno != EINTR) return 1;
        return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
    }
    int marker = open(argv[2], O_CREAT | O_WRONLY | O_EXCL, 0600);
    if (marker < 0) return 1;
    close(marker);
    sleep(30);
    return 0;
}
